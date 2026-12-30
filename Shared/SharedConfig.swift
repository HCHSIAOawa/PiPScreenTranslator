import Foundation

/// Central runtime configuration for local UDP IPC (`127.0.0.1:54321`) and dynamic
/// Broadcast Upload Extension discovery.
///
/// Requires ZERO App Group entitlements so sideloading with Sideloadly / AltStore /
/// SideStore / LiveContainer on a free Apple ID works out of the box.
public enum SharedConfig {
    public static let udpHost = "127.0.0.1"
    public static let udpPort: UInt16 = 54321
    /// Dedicated localhost UDP port streaming 16 kHz mono Int16 PCM from ReplayKit `.audioApp`
    /// (works even when the iPhone is completely muted / volume at 0%).
    public static let audioUDPPort: UInt16 = 54322
    public static let audioSampleRate: Double = 16_000
    /// 4-byte ASCII magic header `"PCM1"` prefixed to each localhost PCM audio datagram.
    public static let audioPacketMagic: [UInt8] = [0x50, 0x43, 0x4D, 0x31]
    public static let extensionSuffix = "BroadcastUpload"

    /// Resolves the embedded Broadcast Upload Extension bundle identifier at runtime
    /// (for `RPSystemBroadcastPickerView.preferredExtension`), automatically matching
    /// any Bundle ID rewritten by sideloading tools.
    public static func resolveBroadcastExtensionBundleID() -> String {
        if let plugInsURL = Bundle.main.builtInPlugInsURL,
           let contents = try? FileManager.default.contentsOfDirectory(
               at: plugInsURL,
               includingPropertiesForKeys: nil,
               options: [.skipsHiddenFiles]
           )
        {
            for url in contents where url.pathExtension == "appex" {
                if let bundle = Bundle(url: url),
                   let extDict = bundle.infoDictionary?["NSExtension"] as? [String: Any],
                   let pointID = extDict["NSExtensionPointIdentifier"] as? String,
                   pointID == "com.apple.broadcast-services-upload",
                   let bundleID = bundle.bundleIdentifier
                {
                    return bundleID
                }
            }
        }

        if let plistExtID = Bundle.main.object(forInfoDictionaryKey: "BroadcastExtensionBundleIdentifier") as? String,
           !plistExtID.isEmpty,
           !plistExtID.contains("$(")
        {
            return plistExtID
        }

        let mainID = Bundle.main.bundleIdentifier ?? "com.hchsiaoawa.piptranslate"
        return "\(mainID).\(extensionSuffix)"
    }
}

/// Keys persisted in Main App `UserDefaults.standard` for OCR settings.
public enum SharedKeys {
    public static let captureInterval = "ocr_capture_interval"
    public static let recognitionMode = "ocr_recognition_mode"
    public static let roiPreset = "ocr_roi_preset"
    public static let customROIX = "ocr_custom_roi_x"
    public static let customROIY = "ocr_custom_roi_y"
    public static let customROIWidth = "ocr_custom_roi_width"
    public static let customROIHeight = "ocr_custom_roi_height"
    public static let similarityThreshold = "ocr_similarity_threshold"
    public static let ocrLanguageCodes = "ocr_language_codes"
}
