import CoreGraphics
import Foundation
import UIKit

/// Supported language options mapping Apple Translation `Locale.Language` identifiers
/// to Vision OCR `recognitionLanguages` codes and sample test phrases.
struct LanguageOption: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let localeIdentifier: String?
    let ocrLanguageCodes: [String]
    let samplePhrase: String

    var isAutoDetect: Bool { localeIdentifier == nil }

    var localeLanguage: Locale.Language? {
        guard let localeIdentifier else { return nil }
        return Locale.Language(identifier: localeIdentifier)
    }

    /// Concrete BCP-47 locale identifier used by `SFSpeechRecognizer` in Voice Mode.
    var speechLocaleIdentifier: String {
        switch id {
        case "zh-Hant": return "zh-TW"
        case "zh-Hans": return "zh-CN"
        case "auto": return "en-US"
        default: return ocrLanguageCodes.first ?? "en-US"
        }
    }

    static let auto = LanguageOption(
        id: "auto",
        displayName: "自動偵測",
        localeIdentifier: nil,
        ocrLanguageCodes: [],
        samplePhrase: "Welcome! Offline PiP screen translation is working."
    )

    static let english = LanguageOption(
        id: "en",
        displayName: "英文 (English)",
        localeIdentifier: "en",
        ocrLanguageCodes: ["en-US"],
        samplePhrase: "Press Start to begin your adventure. Offline translation is ready!"
    )

    static let japanese = LanguageOption(
        id: "ja",
        displayName: "日文 (日本語)",
        localeIdentifier: "ja",
        ocrLanguageCodes: ["ja-JP", "en-US"],
        samplePhrase: "オフライン画面翻訳の準備が完了しました。ゲームを楽しんでください！"
    )

    static let korean = LanguageOption(
        id: "ko",
        displayName: "韓文 (한국어)",
        localeIdentifier: "ko",
        ocrLanguageCodes: ["ko-KR", "en-US"],
        samplePhrase: "오프라인 화면 번역이 준비되었습니다. 게임을 시작하세요!"
    )

    static let traditionalChinese = LanguageOption(
        id: "zh-Hant",
        displayName: "繁體中文",
        localeIdentifier: "zh-Hant",
        ocrLanguageCodes: ["zh-Hant", "en-US"],
        samplePhrase: "離線子母畫面翻譯已就緒，無需網路即可即時翻譯螢幕文字。"
    )

    static let simplifiedChinese = LanguageOption(
        id: "zh-Hans",
        displayName: "簡體中文",
        localeIdentifier: "zh-Hans",
        ocrLanguageCodes: ["zh-Hans", "en-US"],
        samplePhrase: "离线画中画屏幕翻译已准备就绪，无需联网即可实时翻译。"
    )

    static let french = LanguageOption(
        id: "fr",
        displayName: "法文 (Français)",
        localeIdentifier: "fr",
        ocrLanguageCodes: ["fr-FR", "en-US"],
        samplePhrase: "La traduction hors ligne en incrustation est prête."
    )

    static let german = LanguageOption(
        id: "de",
        displayName: "德文 (Deutsch)",
        localeIdentifier: "de",
        ocrLanguageCodes: ["de-DE", "en-US"],
        samplePhrase: "Die Offline-Bildschirmübersetzung ist jetzt bereit."
    )

    static let spanish = LanguageOption(
        id: "es",
        displayName: "西班牙文 (Español)",
        localeIdentifier: "es",
        ocrLanguageCodes: ["es-ES", "en-US"],
        samplePhrase: "La traducción sin conexión en pantalla está lista."
    )

    static let italian = LanguageOption(
        id: "it",
        displayName: "義大利文 (Italiano)",
        localeIdentifier: "it",
        ocrLanguageCodes: ["it-IT", "en-US"],
        samplePhrase: "La traduzione offline sullo schermo è pronta."
    )

    static let portuguese = LanguageOption(
        id: "pt",
        displayName: "葡萄牙文 (Português)",
        localeIdentifier: "pt",
        ocrLanguageCodes: ["pt-BR", "en-US"],
        samplePhrase: "A tradução offline na tela está pronta."
    )

    static let russian = LanguageOption(
        id: "ru",
        displayName: "俄文 (Русский)",
        localeIdentifier: "ru",
        ocrLanguageCodes: ["ru-RU", "en-US"],
        samplePhrase: "Автономный перевод экрана готов к работе."
    )

    static let thai = LanguageOption(
        id: "th",
        displayName: "泰文 (ไทย)",
        localeIdentifier: "th",
        ocrLanguageCodes: ["th-TH", "en-US"],
        samplePhrase: "ระบบแปลหน้าจอแบบออฟไลน์พร้อมใช้งานแล้ว"
    )

    static let vietnamese = LanguageOption(
        id: "vi",
        displayName: "越南文 (Tiếng Việt)",
        localeIdentifier: "vi",
        ocrLanguageCodes: ["vi-VN", "en-US"],
        samplePhrase: "Trình dịch màn hình ngoại tuyến đã sẵn sàng."
    )

    static let allTargets: [LanguageOption] = [
        .traditionalChinese,
        .simplifiedChinese,
        .english,
        .japanese,
        .korean,
        .french,
        .german,
        .spanish,
        .italian,
        .portuguese,
        .russian,
        .thai,
        .vietnamese
    ]

    static let allSources: [LanguageOption] = [.auto] + allTargets

    static func find(id: String?, fallback: LanguageOption) -> LanguageOption {
        guard let id else { return fallback }
        return allSources.first(where: { $0.id == id }) ?? fallback
    }
}

/// Quick shape presets for the Picture-in-Picture floating window.
/// Users can also freely resize to ANY continuous ratio via the drag handle or slider.
enum PiPAspectPreset: String, CaseIterable, Identifiable, Sendable {
    case portraitCard
    case squareCard
    case dialogueCard
    case wideSubtitle

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .portraitCard: return "直卡"
        case .squareCard: return "方塊"
        case .dialogueCard: return "標準"
        case .wideSubtitle: return "寬條"
        }
    }

    var aspectRatio: Double {
        switch self {
        case .portraitCard: return 0.95
        case .squareCard: return 1.35
        case .dialogueCard: return 2.10
        case .wideSubtitle: return 3.40
        }
    }

    static func nearest(to ratio: Double) -> PiPAspectPreset? {
        allCases.first { abs($0.aspectRatio - ratio) < 0.14 }
    }
}

/// Color theme for the rendered PiP subtitle video frames.
enum PiPColorTheme: String, CaseIterable, Identifiable, Sendable {
    case midnight
    case pureBlack
    case cinemaAmber

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .midnight: return "深灰護眼"
        case .pureBlack: return "純黑高對比"
        case .cinemaAmber: return "電影暖黃"
        }
    }

    var backgroundColor: UIColor {
        switch self {
        case .midnight: return UIColor(red: 0.09, green: 0.10, blue: 0.13, alpha: 1.0)
        case .pureBlack: return UIColor.black
        case .cinemaAmber: return UIColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1.0)
        }
    }

    var primaryTextColor: UIColor {
        switch self {
        case .midnight, .pureBlack: return UIColor.white
        case .cinemaAmber: return UIColor(red: 1.0, green: 0.87, blue: 0.45, alpha: 1.0)
        }
    }

    var secondaryTextColor: UIColor {
        switch self {
        case .midnight, .pureBlack: return UIColor(white: 0.70, alpha: 1.0)
        case .cinemaAmber: return UIColor(white: 0.65, alpha: 1.0)
        }
    }

    var borderColor: UIColor {
        switch self {
        case .midnight: return UIColor(white: 1.0, alpha: 0.14)
        case .pureBlack: return UIColor(white: 1.0, alpha: 0.20)
        case .cinemaAmber: return UIColor(red: 1.0, green: 0.85, blue: 0.40, alpha: 0.22)
        }
    }
}

/// User-customizable PiP rendering options persisted in standard UserDefaults.
struct PiPStyleSettings: Equatable, Sendable {
    static let minAspectRatio: Double = 0.85
    static let maxAspectRatio: Double = 3.60

    /// Continuous width-to-height ratio (0.85 = tall card, 1.35 = square-ish, 2.1 = balanced, 3.4 = wide bar).
    var aspectRatio: Double
    var theme: PiPColorTheme
    var showBilingual: Bool
    var maxFontSize: Double

    static let `default` = PiPStyleSettings(
        aspectRatio: PiPAspectPreset.dialogueCard.aspectRatio,
        theme: .midnight,
        showBilingual: false,
        maxFontSize: 34
    )

    /// Crisp even-integer video frame dimensions computed from `aspectRatio`,
    /// balancing sharpness and smooth live resizing in iOS Picture-in-Picture.
    var effectiveRenderSize: CGSize {
        let r = min(max(aspectRatio, Self.minAspectRatio), Self.maxAspectRatio)
        let targetArea: Double = 280_000
        let rawWidth = min(max(sqrt(targetArea * r), 460), 960)
        let rawHeight = min(max(rawWidth / r, 220), 640)
        let evenW = max(460, Int((rawWidth / 2.0).rounded()) * 2)
        let evenH = max(220, Int((rawHeight / 2.0).rounded()) * 2)
        return CGSize(width: evenW, height: evenH)
    }

    var matchedPreset: PiPAspectPreset? {
        PiPAspectPreset.nearest(to: aspectRatio)
    }

    private enum Keys {
        static let aspectRatio = "pip_custom_aspect_ratio"
        static let legacyAspectPreset = "pip_aspect_preset"
        static let theme = "pip_color_theme"
        static let showBilingual = "pip_show_bilingual"
        static let maxFontSize = "pip_max_font_size"
    }

    static func load(from defaults: UserDefaults = .standard) -> PiPStyleSettings {
        let loadedRatio: Double
        if defaults.object(forKey: Keys.aspectRatio) != nil {
            let saved = defaults.double(forKey: Keys.aspectRatio)
            loadedRatio = min(max(saved, Self.minAspectRatio), Self.maxAspectRatio)
        } else if let legacy = defaults.string(forKey: Keys.legacyAspectPreset),
                  let preset = PiPAspectPreset(rawValue: legacy)
        {
            loadedRatio = preset.aspectRatio
        } else {
            loadedRatio = Self.default.aspectRatio
        }

        let theme = defaults.string(forKey: Keys.theme)
            .flatMap(PiPColorTheme.init(rawValue:)) ?? Self.default.theme
        let bilingual = defaults.object(forKey: Keys.showBilingual) != nil
            ? defaults.bool(forKey: Keys.showBilingual)
            : Self.default.showBilingual
        let font = defaults.double(forKey: Keys.maxFontSize)
        let clampedFont = font >= 18 ? min(font, 56) : Self.default.maxFontSize

        return PiPStyleSettings(
            aspectRatio: loadedRatio,
            theme: theme,
            showBilingual: bilingual,
            maxFontSize: clampedFont
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(aspectRatio, forKey: Keys.aspectRatio)
        defaults.set(theme.rawValue, forKey: Keys.theme)
        defaults.set(showBilingual, forKey: Keys.showBilingual)
        defaults.set(maxFontSize, forKey: Keys.maxFontSize)
    }
}

/// A single completed translation item stored in recent history.
struct TranslationRecord: Identifiable, Equatable, Sendable {
    let id = UUID()
    let timestamp: Date
    let originalText: String
    let translatedText: String
}
