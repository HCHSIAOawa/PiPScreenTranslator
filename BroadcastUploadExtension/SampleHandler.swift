import CoreMedia
import Darwin
import Foundation
import ImageIO
import Network
import QuartzCore
import ReplayKit
import Vision

/// ReplayKit Broadcast Upload Extension entry point supporting BOTH:
/// 1. **Screen OCR Mode** (`.video`): throttled Vision OCR inside `autoreleasepool` -> UDP `:54321`.
/// 2. **Muted Video/App Audio Mode** (`.audioApp`): digital internal audio capture (works even
///    when iPhone is muted / volume at 0%), resampled to 16 kHz mono Int16 PCM -> UDP `:54322`,
///    with Vision OCR automatically bypassed to save memory & battery.
///
/// Strictly ignores `.audioMic` so Real Microphone Mode stays completely isolated in the Main App.
final class SampleHandler: RPBroadcastSampleHandler {
    private let stateLock = NSLock()
    private let audioLock = NSLock()

    private let udpSender = LocalUDPSender(host: SharedConfig.udpHost, port: SharedConfig.udpPort)
    private let audioSender = LocalAudioUDPSender(host: SharedConfig.udpHost, port: SharedConfig.audioUDPPort)
    private let audioResampler = AppAudioResampler()

    private var lastProcessTime: TimeInterval = 0
    private var lastSettingsSyncTime: TimeInterval = 0
    private var lastPausedSignalTime: TimeInterval = 0
    private var lastAudioPacketSentTime: TimeInterval = 0
    private var lastRecognizedText: String = ""
    private var isProcessingFrame: Bool = false
    private var isPausedByMainApp: Bool = false
    private var shouldStreamAppAudio: Bool = false
    private var cachedSettings: OCRSettings = .default

    // MARK: - Broadcast Lifecycle

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let now = CACurrentMediaTime()
        stateLock.lock()
        lastProcessTime = 0
        lastSettingsSyncTime = now
        lastPausedSignalTime = now
        lastAudioPacketSentTime = 0
        lastRecognizedText = ""
        isProcessingFrame = false
        // Pause OCR briefly until the first UDP reply tells us active mode & foreground state
        isPausedByMainApp = true
        shouldStreamAppAudio = false
        cachedSettings = .default
        stateLock.unlock()

        audioLock.lock()
        audioResampler.reset()
        audioLock.unlock()

        sendBroadcastState(active: true, message: "畫面連線中")
    }

    override func broadcastPaused() {
        audioSender.stop()
        sendBroadcastState(active: false, message: "已暫停")
    }

    override func broadcastResumed() {
        sendBroadcastState(active: true, message: "已恢復")
    }

    override func broadcastFinished() {
        audioSender.stop()
        audioLock.lock()
        audioResampler.reset()
        audioLock.unlock()
        sendBroadcastState(active: false, message: "已停止")
    }

    // MARK: - Sample Buffer Processing

    override func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        with sampleBufferType: RPSampleBufferType
    ) {
        switch sampleBufferType {
        case .video:
            handleVideoBuffer(sampleBuffer)
        case .audioApp:
            handleAppAudioBuffer(sampleBuffer)
        case .audioMic:
            // Intentionally ignored: Real Microphone Mode runs independently in the Main App
            return
        @unknown default:
            return
        }
    }

    // MARK: - Internal App Audio Streaming (.audioApp -> 16 kHz Mono PCM -> UDP :54322)

    private func handleAppAudioBuffer(_ sampleBuffer: CMSampleBuffer) {
        let now = CACurrentMediaTime()
        var streamEnabled = false
        var shouldSyncSettings = false

        stateLock.lock()
        streamEnabled = shouldStreamAppAudio
        if now - lastSettingsSyncTime >= 1.2 {
            lastSettingsSyncTime = now
            shouldSyncSettings = true
        }
        stateLock.unlock()

        if shouldSyncSettings {
            requestSettingsSync()
        }

        guard streamEnabled else { return }

        autoreleasepool {
            audioLock.lock()
            let packets = audioResampler.process(sampleBuffer: sampleBuffer)
            audioLock.unlock()

            guard !packets.isEmpty else { return }
            stateLock.lock()
            lastAudioPacketSentTime = now
            stateLock.unlock()

            for packet in packets {
                audioSender.sendAudioFrame(packet)
            }
        }
    }

    // MARK: - Video Frame Processing (.video -> Vision OCR -> UDP :54321)

    private func handleVideoBuffer(_ sampleBuffer: CMSampleBuffer) {
        let now = CACurrentMediaTime()
        var shouldSyncSettings = false
        var paused = false
        var audioModeActive = false

        stateLock.lock()
        // Auto-release OCR pause only if not in media-audio mode and Main App stopped replying > 3.5s
        if isPausedByMainApp && !shouldStreamAppAudio && (now - lastPausedSignalTime) > 3.5 {
            isPausedByMainApp = false
        }
        paused = isPausedByMainApp
        audioModeActive = shouldStreamAppAudio

        // Poll settings quickly (0.7s) when OCR is paused or audio mode active so mode switches apply immediately
        let syncInterval: TimeInterval = (paused || audioModeActive) ? 0.7 : 2.0
        if now - lastSettingsSyncTime >= syncInterval {
            lastSettingsSyncTime = now
            shouldSyncSettings = true
        }

        // Skip Vision OCR completely when paused OR in Media Audio mode (keeps RAM ~12–18 MB)
        if paused || audioModeActive {
            stateLock.unlock()
            if shouldSyncSettings {
                requestSettingsSync()
            }
            return
        }

        let settings = cachedSettings
        guard !isProcessingFrame, (now - lastProcessTime) >= settings.captureInterval else {
            stateLock.unlock()
            if shouldSyncSettings {
                requestSettingsSync()
            }
            return
        }
        isProcessingFrame = true
        lastProcessTime = now
        stateLock.unlock()

        defer {
            stateLock.lock()
            isProcessingFrame = false
            stateLock.unlock()
        }

        if shouldSyncSettings {
            requestSettingsSync()
        }

        // Enforce immediate release of Vision & CoreVideo temporary buffers to keep RAM < 35 MB
        autoreleasepool {
            performOCR(on: sampleBuffer, settings: settings)
        }
    }

    // MARK: - Vision OCR

    private func performOCR(on sampleBuffer: CMSampleBuffer, settings: OCRSettings) {
        let orientation = imageOrientation(from: sampleBuffer)
        let excludeStatusBar = (settings.roiPreset == .fullScreen)

        var recognizedText = ""
        let request = VNRecognizeTextRequest { req, _ in
            guard let observations = req.results as? [VNRecognizedTextObservation],
                  !observations.isEmpty
            else { return }

            let sorted = observations.sorted { lhs, rhs in
                let yDiff = abs(lhs.boundingBox.midY - rhs.boundingBox.midY)
                let lineThreshold = max(lhs.boundingBox.height, rhs.boundingBox.height) * 0.5
                if yDiff > lineThreshold {
                    return lhs.boundingBox.midY > rhs.boundingBox.midY
                }
                return lhs.boundingBox.minX < rhs.boundingBox.minX
            }

            let lines = sorted.compactMap { observation -> String? in
                if excludeStatusBar && observation.boundingBox.midY > 0.935 {
                    return nil
                }
                guard let candidate = observation.topCandidates(1).first,
                      candidate.confidence >= 0.45
                else { return nil }
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }

            recognizedText = OCRTextFilter.filterRecognizedLines(lines)
        }

        configureRequest(request, settings: settings)

        let handler = VNImageRequestHandler(
            cmSampleBuffer: sampleBuffer,
            orientation: orientation,
            options: [:]
        )

        do {
            try handler.perform([request])
        } catch {
            return
        }

        let cleanedText = recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedText.isEmpty else { return }

        stateLock.lock()
        let previousText = lastRecognizedText
        let shouldSkip = !previousText.isEmpty && TextSimilarity.isSimilar(
            cleanedText,
            previousText,
            threshold: settings.similarityThreshold
        )
        if !shouldSkip {
            lastRecognizedText = cleanedText
        }
        stateLock.unlock()

        guard !shouldSkip else { return }

        sendOCRText(cleanedText)
    }

    private func configureRequest(_ request: VNRecognizeTextRequest, settings: OCRSettings) {
        var desiredLevel: VNRequestTextRecognitionLevel =
            (settings.recognitionMode == .accurate) ? .accurate : .fast

        request.recognitionLevel = desiredLevel
        request.usesLanguageCorrection = true
        request.regionOfInterest = settings.effectiveRegionOfInterest

        if settings.ocrLanguageCodes.isEmpty {
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
        } else {
            if desiredLevel == .fast {
                let fastSupported = (try? request.supportedRecognitionLanguages()) ?? []
                let needsAccurate = settings.ocrLanguageCodes.contains { code in
                    let prefix = code.split(separator: "-").first.map(String.init) ?? code
                    return !fastSupported.contains(where: { $0 == code || $0.hasPrefix(prefix) })
                }
                if needsAccurate {
                    desiredLevel = .accurate
                    request.recognitionLevel = .accurate
                }
            }
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = settings.ocrLanguageCodes
        }
    }

    private func imageOrientation(from sampleBuffer: CMSampleBuffer) -> CGImagePropertyOrientation {
        guard let attachment = CMGetAttachment(
            sampleBuffer,
            key: RPVideoSampleOrientationKey as CFString,
            attachmentModeOut: nil
        ) as? NSNumber else {
            return .up
        }
        return CGImagePropertyOrientation(rawValue: attachment.uint32Value) ?? .up
    }

    // MARK: - Localhost UDP Control IPC (127.0.0.1:54321)

    private func sendOCRText(_ text: String) {
        let packet = LocalUDPPacket(
            kind: .ocr,
            text: text,
            active: true,
            statusMessage: "螢幕辨識進行中",
            memoryMB: currentResidentMemoryMB(),
            audioStreaming: false
        )
        udpSender.send(packet) { [weak self] remoteSettings in
            self?.applyRemoteSettings(remoteSettings)
        }
    }

    private func sendBroadcastState(active: Bool, message: String) {
        let packet = LocalUDPPacket(
            kind: .state,
            active: active,
            statusMessage: message,
            memoryMB: currentResidentMemoryMB(),
            audioStreaming: active ? isRecentlyStreamingAudio() : false
        )
        udpSender.send(packet) { [weak self] remoteSettings in
            self?.applyRemoteSettings(remoteSettings)
        }
    }

    private func requestSettingsSync() {
        let packet = LocalUDPPacket(
            kind: .syncSettings,
            active: true,
            memoryMB: currentResidentMemoryMB(),
            audioStreaming: isRecentlyStreamingAudio()
        )
        udpSender.send(packet) { [weak self] remoteSettings in
            self?.applyRemoteSettings(remoteSettings)
        }
    }

    private func isRecentlyStreamingAudio() -> Bool {
        let now = CACurrentMediaTime()
        stateLock.lock()
        let active = shouldStreamAppAudio && (now - lastAudioPacketSentTime) < 2.0
        stateLock.unlock()
        return active
    }

    private func applyRemoteSettings(_ payload: OCRSettingsPayload) {
        let updated = payload.toOCRSettings()
        let now = CACurrentMediaTime()
        var didDisableAudio = false

        stateLock.lock()
        cachedSettings = updated
        isPausedByMainApp = payload.pauseOCR
        if shouldStreamAppAudio && !payload.streamAppAudio {
            didDisableAudio = true
        }
        shouldStreamAppAudio = payload.streamAppAudio
        if payload.pauseOCR {
            lastPausedSignalTime = now
            lastRecognizedText = ""
        }
        stateLock.unlock()

        if didDisableAudio {
            audioSender.stop()
            audioLock.lock()
            audioResampler.reset()
            audioLock.unlock()
        }
    }

    /// Returns current process resident memory footprint in MiB (useful to verify < 50 MB cap).
    private func currentResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result: kern_return_t = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }
}
