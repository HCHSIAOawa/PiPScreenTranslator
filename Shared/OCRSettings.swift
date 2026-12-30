import CoreGraphics
import Foundation

/// OCR recognition speed vs accuracy setting shared between App and Extension.
public enum OCRRecognitionMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case fast
    case accurate

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fast: return "快速省電（推薦）"
        case .accurate: return "高精準（字體複雜時用）"
        }
    }
}

/// Preset screen capture regions in Vision normalized coordinates (origin at bottom-left).
public enum OCRROIPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case fullScreen
    case bottomSubtitles
    case lowerHalf
    case centerDialogue
    case topBanner
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fullScreen: return "整個畫面"
        case .bottomSubtitles: return "下方字幕"
        case .lowerHalf: return "下半畫面"
        case .centerDialogue: return "中間對話"
        case .topBanner: return "上方區域"
        case .custom: return "自己框選"
        }
    }

    /// Vision normalized `regionOfInterest` rect (origin at bottom-left, values in 0...1).
    /// Top 7% (iOS status bar: clock, Dynamic Island, signal, battery) is excluded by default.
    public var normalizedRect: CGRect {
        switch self {
        case .fullScreen:
            return CGRect(x: 0.0, y: 0.04, width: 1.0, height: 0.89)
        case .bottomSubtitles:
            return CGRect(x: 0.04, y: 0.05, width: 0.92, height: 0.28)
        case .lowerHalf:
            return CGRect(x: 0.04, y: 0.04, width: 0.92, height: 0.46)
        case .centerDialogue:
            return CGRect(x: 0.06, y: 0.28, width: 0.88, height: 0.40)
        case .topBanner:
            return CGRect(x: 0.04, y: 0.64, width: 0.92, height: 0.28)
        case .custom:
            return CGRect(x: 0.05, y: 0.08, width: 0.90, height: 0.30)
        }
    }
}

/// Shared OCR configuration persisted in Main App `UserDefaults.standard` and synced
/// live to the Broadcast Extension over localhost UDP replies.
public struct OCRSettings: Equatable, Sendable {
    public var captureInterval: TimeInterval
    public var recognitionMode: OCRRecognitionMode
    public var roiPreset: OCRROIPreset
    public var customROI: CGRect
    public var similarityThreshold: Double
    /// BCP-47 language codes for Vision OCR (empty = automatic detection).
    public var ocrLanguageCodes: [String]

    public static let `default` = OCRSettings(
        captureInterval: 0.8,
        recognitionMode: .fast,
        roiPreset: .fullScreen,
        customROI: CGRect(x: 0.05, y: 0.08, width: 0.90, height: 0.30),
        similarityThreshold: 0.90,
        ocrLanguageCodes: ["en-US"]
    )

    public init(
        captureInterval: TimeInterval,
        recognitionMode: OCRRecognitionMode,
        roiPreset: OCRROIPreset,
        customROI: CGRect,
        similarityThreshold: Double,
        ocrLanguageCodes: [String]
    ) {
        self.captureInterval = captureInterval
        self.recognitionMode = recognitionMode
        self.roiPreset = roiPreset
        self.customROI = customROI
        self.similarityThreshold = similarityThreshold
        self.ocrLanguageCodes = ocrLanguageCodes
    }

    /// Effective Vision `regionOfInterest` clamped strictly to `[0, 1] x [0, 1]`.
    public var effectiveRegionOfInterest: CGRect {
        let raw = (roiPreset == .custom) ? customROI : roiPreset.normalizedRect
        let x = min(max(raw.origin.x, 0.0), 0.95)
        let y = min(max(raw.origin.y, 0.0), 0.95)
        let maxW = 1.0 - x
        let maxH = 1.0 - y
        let w = min(max(raw.size.width, 0.05), maxW)
        let h = min(max(raw.size.height, 0.05), maxH)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    public static func load(from defaults: UserDefaults?) -> OCRSettings {
        guard let defaults else { return .default }

        let storedInterval = defaults.double(forKey: SharedKeys.captureInterval)
        let interval = storedInterval >= 0.3 ? min(storedInterval, 3.0) : OCRSettings.default.captureInterval

        let mode = defaults.string(forKey: SharedKeys.recognitionMode)
            .flatMap(OCRRecognitionMode.init(rawValue:)) ?? OCRSettings.default.recognitionMode

        let preset = defaults.string(forKey: SharedKeys.roiPreset)
            .flatMap(OCRROIPreset.init(rawValue:)) ?? OCRSettings.default.roiPreset

        let hasCustomWidth = defaults.object(forKey: SharedKeys.customROIWidth) != nil
        let customRect: CGRect
        if hasCustomWidth {
            customRect = CGRect(
                x: defaults.double(forKey: SharedKeys.customROIX),
                y: defaults.double(forKey: SharedKeys.customROIY),
                width: defaults.double(forKey: SharedKeys.customROIWidth),
                height: defaults.double(forKey: SharedKeys.customROIHeight)
            )
        } else {
            customRect = OCRSettings.default.customROI
        }

        let hasThreshold = defaults.object(forKey: SharedKeys.similarityThreshold) != nil
        let threshold = hasThreshold
            ? min(max(defaults.double(forKey: SharedKeys.similarityThreshold), 0.50), 1.0)
            : OCRSettings.default.similarityThreshold

        let languages = defaults.stringArray(forKey: SharedKeys.ocrLanguageCodes)
            ?? OCRSettings.default.ocrLanguageCodes

        return OCRSettings(
            captureInterval: interval,
            recognitionMode: mode,
            roiPreset: preset,
            customROI: customRect,
            similarityThreshold: threshold,
            ocrLanguageCodes: languages
        )
    }

    public func save(to defaults: UserDefaults?) {
        guard let defaults else { return }
        defaults.set(captureInterval, forKey: SharedKeys.captureInterval)
        defaults.set(recognitionMode.rawValue, forKey: SharedKeys.recognitionMode)
        defaults.set(roiPreset.rawValue, forKey: SharedKeys.roiPreset)
        defaults.set(Double(customROI.origin.x), forKey: SharedKeys.customROIX)
        defaults.set(Double(customROI.origin.y), forKey: SharedKeys.customROIY)
        defaults.set(Double(customROI.size.width), forKey: SharedKeys.customROIWidth)
        defaults.set(Double(customROI.size.height), forKey: SharedKeys.customROIHeight)
        defaults.set(similarityThreshold, forKey: SharedKeys.similarityThreshold)
        defaults.set(ocrLanguageCodes, forKey: SharedKeys.ocrLanguageCodes)
    }
}

/// Wire-serializable snapshot of `OCRSettings` + foreground pause state exchanged over localhost UDP.
public struct OCRSettingsPayload: Codable, Sendable {
    public let captureInterval: TimeInterval
    public let recognitionMode: OCRRecognitionMode
    public let roiPreset: OCRROIPreset
    public let customROIX: Double
    public let customROIY: Double
    public let customROIWidth: Double
    public let customROIHeight: Double
    public let similarityThreshold: Double
    public let ocrLanguageCodes: [String]
    /// When `true`, the Main App is currently in the foreground (or in another mode), so the
    /// Extension pauses Vision OCR to avoid scanning the App's own UI or wasting RAM.
    public let pauseOCR: Bool
    /// When `true`, the user is in Media Audio Mode (影片語音模式), so the Extension captures
    /// internal ReplayKit `.audioApp` PCM audio (works even when muted) and streams 16 kHz mono
    /// PCM over localhost UDP port 54322 to the Main App.
    public let streamAppAudio: Bool

    public init(from settings: OCRSettings, pauseOCR: Bool = false, streamAppAudio: Bool = false) {
        self.captureInterval = settings.captureInterval
        self.recognitionMode = settings.recognitionMode
        self.roiPreset = settings.roiPreset
        self.customROIX = Double(settings.customROI.origin.x)
        self.customROIY = Double(settings.customROI.origin.y)
        self.customROIWidth = Double(settings.customROI.size.width)
        self.customROIHeight = Double(settings.customROI.size.height)
        self.similarityThreshold = settings.similarityThreshold
        self.ocrLanguageCodes = settings.ocrLanguageCodes
        self.pauseOCR = pauseOCR
        self.streamAppAudio = streamAppAudio
    }

    public func toOCRSettings() -> OCRSettings {
        OCRSettings(
            captureInterval: min(max(captureInterval, 0.3), 3.0),
            recognitionMode: recognitionMode,
            roiPreset: roiPreset,
            customROI: CGRect(
                x: customROIX,
                y: customROIY,
                width: customROIWidth,
                height: customROIHeight
            ),
            similarityThreshold: min(max(similarityThreshold, 0.50), 1.0),
            ocrLanguageCodes: ocrLanguageCodes
        )
    }
}
