import CoreMedia
import Darwin
import Foundation
import ImageIO
import Network
import QuartzCore
import ReplayKit
import Vision

/// ReplayKit Broadcast Upload Extension entry point.
///
/// Strictly throttles incoming 30–60 fps video frames, runs on-device Vision OCR inside an
/// `autoreleasepool` to stay comfortably under iOS's 50 MB extension memory limit, pauses
/// automatically while the Main App is in the foreground (preventing recursive self-OCR),
/// suppresses status-bar noise & flicker, and sends OCR text over localhost UDP (`127.0.0.1:54321`).
final class SampleHandler: RPBroadcastSampleHandler {
    private let stateLock = NSLock()
    private let udpSender = LocalUDPSender(host: SharedConfig.udpHost, port: SharedConfig.udpPort)

    private var lastProcessTime: TimeInterval = 0
    private var lastSettingsSyncTime: TimeInterval = 0
    private var lastPausedSignalTime: TimeInterval = 0
    private var lastRecognizedText: String = ""
    private var isProcessingFrame: Bool = false
    private var isPausedByMainApp: Bool = false
    private var cachedSettings: OCRSettings = .default

    // MARK: - Broadcast Lifecycle

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let now = CACurrentMediaTime()
        stateLock.lock()
        lastProcessTime = 0
        lastSettingsSyncTime = now
        lastPausedSignalTime = now
        lastRecognizedText = ""
        isProcessingFrame = false
        // Pause briefly until the first UDP reply confirms whether the user has left the Main App
        isPausedByMainApp = true
        cachedSettings = .default
        stateLock.unlock()

        sendBroadcastState(active: true, message: "螢幕辨識進行中")
    }

    override func broadcastPaused() {
        sendBroadcastState(active: false, message: "螢幕辨識已暫停")
    }

    override func broadcastResumed() {
        sendBroadcastState(active: true, message: "螢幕辨識已恢復")
    }

    override func broadcastFinished() {
        sendBroadcastState(active: false, message: "螢幕辨識已停止")
    }

    // MARK: - Frame Processing

    override func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        with sampleBufferType: RPSampleBufferType
    ) {
        guard sampleBufferType == .video else { return }

        let now = CACurrentMediaTime()
        var shouldSyncSettings = false
        var paused = false

        stateLock.lock()
        // Auto-release pause if Main App stopped replying for > 3.5s
        if isPausedByMainApp && (now - lastPausedSignalTime) > 3.5 {
            isPausedByMainApp = false
        }
        paused = isPausedByMainApp

        // Poll settings faster (0.7s) while paused so switching out of Main App resumes immediately
        let syncInterval: TimeInterval = paused ? 0.7 : 2.0
        if now - lastSettingsSyncTime >= syncInterval {
            lastSettingsSyncTime = now
            shouldSyncSettings = true
        }

        if paused {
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

            // Sort observations in natural reading order (top-to-bottom, then left-to-right).
            // Vision coordinates have origin at bottom-left, so higher midY = higher on screen.
            let sorted = observations.sorted { lhs, rhs in
                let yDiff = abs(lhs.boundingBox.midY - rhs.boundingBox.midY)
                let lineThreshold = max(lhs.boundingBox.height, rhs.boundingBox.height) * 0.5
                if yDiff > lineThreshold {
                    return lhs.boundingBox.midY > rhs.boundingBox.midY
                }
                return lhs.boundingBox.minX < rhs.boundingBox.minX
            }

            let lines = sorted.compactMap { observation -> String? in
                // Extra safeguard: drop top status-bar region (clock/battery/Dynamic Island)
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
            // Auto language detection requires `.accurate` for non-Latin scripts (CJK, etc.)
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
        } else {
            // Vision's `.fast` model only supports Latin scripts; automatically upgrade to
            // `.accurate` if any requested language (e.g. ja-JP, ko-KR, zh-Hans) isn't supported in `.fast`.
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

    // MARK: - Localhost UDP IPC (127.0.0.1:54321)

    private func sendOCRText(_ text: String) {
        let packet = LocalUDPPacket(
            kind: .ocr,
            text: text,
            active: true,
            statusMessage: "螢幕辨識進行中",
            memoryMB: currentResidentMemoryMB()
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
            memoryMB: currentResidentMemoryMB()
        )
        udpSender.send(packet) { [weak self] remoteSettings in
            self?.applyRemoteSettings(remoteSettings)
        }
    }

    private func requestSettingsSync() {
        let packet = LocalUDPPacket(
            kind: .syncSettings,
            memoryMB: currentResidentMemoryMB()
        )
        udpSender.send(packet) { [weak self] remoteSettings in
            self?.applyRemoteSettings(remoteSettings)
        }
    }

    private func applyRemoteSettings(_ payload: OCRSettingsPayload) {
        let updated = payload.toOCRSettings()
        let now = CACurrentMediaTime()
        stateLock.lock()
        cachedSettings = updated
        isPausedByMainApp = payload.pauseOCR
        if payload.pauseOCR {
            lastPausedSignalTime = now
            // Reset last recognized text while paused in Main App so switching back
            // to the target game/app translates the very first frame immediately.
            lastRecognizedText = ""
        }
        stateLock.unlock()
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
