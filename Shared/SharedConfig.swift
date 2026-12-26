import Foundation

/// Central configuration and runtime discovery for App Groups, Extension Bundle ID,
/// shared UserDefaults keys, and Darwin Notification names.
///
/// Supports both Xcode builds and sideloaded builds (AltStore / SideStore / LiveContainer / Sideloadly)
/// by automatically inspecting `embedded.mobileprovision` and `builtInPlugInsURL` when present.
public enum SharedConfig {
    public static let defaultAppGroupID = "group.com.hchsiaoawa.piptranslate"
    public static let extensionSuffix = "BroadcastUpload"

    /// Resolves the active App Group identifier at runtime.
    public static let appGroupID: String = resolveAppGroupID()

    /// Whether the resolved App Group container is accessible to this process.
    public static var isAppGroupAccessible: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) != nil
    }

    /// Shared `UserDefaults` suite backed by the resolved App Group.
    public static var sharedDefaults: UserDefaults? {
        UserDefaults(suiteName: appGroupID)
    }

    /// Darwin notification posted when new OCR text is written to shared defaults.
    public static var ocrUpdatedNotification: String {
        "\(appGroupID).ocrUpdated"
    }

    /// Darwin notification posted when broadcast lifecycle state changes.
    public static var broadcastStateNotification: String {
        "\(appGroupID).broadcastStateChanged"
    }

    /// Resolves the embedded Broadcast Upload Extension bundle identifier (for `RPSystemBroadcastPickerView`).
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

    // MARK: - Private Resolution Helpers

    private static func resolveAppGroupID() -> String {
        var candidates: [String] = []

        // 1. Inspect embedded.mobileprovision (most accurate for re-signed / sideloaded IPAs)
        if let provisionedGroups = readAppGroupsFromMobileProvision() {
            candidates.append(contentsOf: provisionedGroups)
        }

        // 2. Inspect Info.plist AppGroupIdentifier
        if let plistGroup = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String,
           !plistGroup.isEmpty,
           !plistGroup.contains("$(")
        {
            candidates.append(plistGroup)
        }

        // 3. Derive from parent bundle ID ("group.<parentBundleID>")
        if let parentBundleID = resolveParentBundleID() {
            candidates.append("group.\(parentBundleID)")
        }

        // 4. Fallback default
        candidates.append(defaultAppGroupID)

        // Deduplicate while preserving priority order
        var seen = Set<String>()
        let uniqueCandidates = candidates.filter { seen.insert($0).inserted }

        // Prefer the first candidate with a valid container URL on disk
        for candidate in uniqueCandidates {
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: candidate) != nil {
                return candidate
            }
        }

        return uniqueCandidates.first ?? defaultAppGroupID
    }

    private static func resolveParentBundleID() -> String? {
        guard let currentID = Bundle.main.bundleIdentifier, !currentID.isEmpty else {
            return nil
        }
        if Bundle.main.bundlePath.hasSuffix(".appex") {
            let parts = currentID.split(separator: ".")
            if parts.count > 1 {
                return parts.dropLast().joined(separator: ".")
            }
        }
        return currentID
    }

    private static func readAppGroupsFromMobileProvision() -> [String]? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .isoLatin1),
              let plistStart = content.range(of: "<plist"),
              let plistEnd = content.range(of: "</plist>")
        else {
            return nil
        }

        let plistString = String(content[plistStart.lowerBound..<plistEnd.upperBound])
        guard let plistData = plistString.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String],
              !groups.isEmpty
        else {
            return nil
        }
        return groups
    }
}

/// Shared keys used across the Main App and Broadcast Upload Extension via App Group UserDefaults.
public enum SharedKeys {
    public static let ocrRawText = "ocr_raw_text"
    public static let ocrTimestamp = "ocr_timestamp"
    public static let broadcastActive = "broadcast_active"
    public static let broadcastStatusMessage = "broadcast_status_message"
    public static let extensionMemoryMB = "extension_memory_mb"

    // Shared OCR settings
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

/// Minimal wrapper for posting cross-process Darwin Notifications.
public enum DarwinNotificationPoster {
    public static func post(name: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
    }
}
