import CoreMedia
import Darwin
import Foundation
import ImageIO
import QuartzCore
import ReplayKit
import Vision

/// ReplayKit Broadcast Upload Extension entry point.
///
/// Strictly throttles incoming 30–60 fps video frames, runs on-device Vision OCR inside an
/// `autoreleasepool` to stay comfortably under iOS's 50 MB extension memory limit, suppresses
/// flickering noise via `TextSimilarity`, and forwards plain text to the Main App via
/// App Group `UserDefaults` + Darwin Notifications.
final class SampleHandler: RPBroadcastSampleHandler {
    private let stateLock = NSLock()
    private var lastProcessTime: TimeInterval = 0
    private var lastSettingsReloadTime: TimeInterval = 0
    private var lastRecognizedText: String = ""
    private var isProcessingFrame: Bool = false
    private var cachedSettings: OCRSettings = .default

    private var sharedDefaults: UserDefaults? {
        SharedConfig.sharedDefaults
    }

    // MARK: - Broadcast Lifecycle

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        stateLock.lock()
        lastProcessTime = 0
        lastSettingsReloadTime = 0
        lastRecognizedText = ""
        isProcessingFrame = false
        cachedSettings = OCRSettings.load(from: sharedDefaults)
        stateLock.unlock()

        updateBroadcastState(active: true, message: "螢幕辨識進行中")
    }

    override func broadcastPaused() {
        updateBroadcastState(active: false, message: "螢幕辨識已暫停")
    }

    override func broadcastResumed() {
        updateBroadcastState(active: true, message: "螢幕辨識已恢復")
    }

    override func broadcastFinished() {
        updateBroadcastState(active: false, message: "螢幕辨識已停止")
    }

    // MARK: - Frame Processing

    override func processSampleBuffer(
        _ sampleBuffer: CMSampleBuffer,
        with sampleBufferType: RPSampleBufferType
    ) {
        guard sampleBufferType == .video else { return }

        let now = CACurrentMediaTime()

        stateLock.lock()
        // Reload shared settings every 2 seconds so changes in Main App take effect live
        if now - lastSettingsReloadTime > 2.0 {
            cachedSettings = OCRSettings.load(from: sharedDefaults)
            lastSettingsReloadTime = now
        }
        let settings = cachedSettings

        guard !isProcessingFrame, (now - lastProcessTime) >= settings.captureInterval else {
            stateLock.unlock()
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

        // Enforce immediate release of Vision & CoreVideo temporary buffers to keep RAM < 35 MB
        autoreleasepool {
            performOCR(on: sampleBuffer, settings: settings)
        }
    }

    // MARK: - Vision OCR

    private func performOCR(on sampleBuffer: CMSampleBuffer, settings: OCRSettings) {
        let orientation = imageOrientation(from: sampleBuffer)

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
                guard let candidate = observation.topCandidates(1).first,
                      candidate.confidence >= 0.3
                else { return nil }
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            recognizedText = lines.joined(separator: "\n")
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
            // Silently ignore transient frame errors; next throttled frame will retry
            return
        }

        // Record resident memory telemetry periodically for diagnostics
        if let defaults = sharedDefaults {
            defaults.set(currentResidentMemoryMB(), forKey: SharedKeys.extensionMemoryMB)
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

        guard let defaults = sharedDefaults else { return }
        defaults.set(cleanedText, forKey: SharedKeys.ocrRawText)
        defaults.set(Date().timeIntervalSince1970, forKey: SharedKeys.ocrTimestamp)

        DarwinNotificationPoster.post(name: SharedConfig.ocrUpdatedNotification)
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

    private func updateBroadcastState(active: Bool, message: String) {
        guard let defaults = sharedDefaults else { return }
        defaults.set(active, forKey: SharedKeys.broadcastActive)
        defaults.set(message, forKey: SharedKeys.broadcastStatusMessage)
        defaults.set(currentResidentMemoryMB(), forKey: SharedKeys.extensionMemoryMB)
        DarwinNotificationPoster.post(name: SharedConfig.broadcastStateNotification)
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
