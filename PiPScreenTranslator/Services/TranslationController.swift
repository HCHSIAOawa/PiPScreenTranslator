import Foundation
import NaturalLanguage
import SwiftUI
import Translation

/// Represents the on-device offline language pack status for the selected language pair.
enum LanguagePackStatus: Equatable {
    case checking
    case installed
    case needsDownload
    case unsupported
    case autoDetectMode

    var label: String {
        switch self {
        case .checking: return "檢查離線語言包中..."
        case .installed: return "離線語言包已安裝"
        case .needsDownload: return "需要下載離線語言包"
        case .unsupported: return "系統不支援此語言組合"
        case .autoDetectMode: return "自動偵測模式（翻譯時依需要下載）"
        }
    }
}

/// Coordinates Apple's on-device `Translation` framework session, language pack availability,
/// shared OCR settings synchronization, and the continuous background translation loop.
@MainActor
final class TranslationController: ObservableObject {
    @Published var sourceLanguage: LanguageOption {
        didSet {
            UserDefaults.standard.set(sourceLanguage.id, forKey: Keys.sourceLanguageID)
            syncOCRLanguages()
            rebuildSessionConfiguration()
        }
    }

    @Published var targetLanguage: LanguageOption {
        didSet {
            UserDefaults.standard.set(targetLanguage.id, forKey: Keys.targetLanguageID)
            rebuildSessionConfiguration()
        }
    }

    @Published var ocrSettings: OCRSettings {
        didSet {
            ocrSettings.save(to: UserDefaults.standard)
        }
    }

    @Published var translationConfig: TranslationSession.Configuration?
    @Published private(set) var packStatus: LanguagePackStatus = .checking
    @Published private(set) var latestTranslatedText: String = ""
    @Published private(set) var lastLatencyMs: Int = 0
    @Published private(set) var isTranslating: Bool = false
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var history: [TranslationRecord] = []

    private var shouldPrepareDownloadOnNextTask = false
    private var pendingAutoText: String?
    private var activeAutoSourceIdentifier: String?

    private enum Keys {
        static let sourceLanguageID = "selected_source_language_id"
        static let targetLanguageID = "selected_target_language_id"
    }

    init() {
        let savedSource = LanguageOption.find(
            id: UserDefaults.standard.string(forKey: Keys.sourceLanguageID),
            fallback: .english
        )
        let savedTarget = LanguageOption.find(
            id: UserDefaults.standard.string(forKey: Keys.targetLanguageID),
            fallback: .traditionalChinese
        )
        self.sourceLanguage = savedSource
        self.targetLanguage = savedTarget
        self.ocrSettings = OCRSettings.load(from: UserDefaults.standard)

        syncOCRLanguages()
        rebuildSessionConfiguration()
    }

    // MARK: - User Actions

    func swapLanguages() {
        guard !sourceLanguage.isAutoDetect else { return }
        let oldSource = sourceLanguage
        let oldTarget = targetLanguage
        sourceLanguage = oldTarget
        targetLanguage = oldSource
    }

    /// Prompts Apple's system sheet to download the offline language pack ahead of time.
    func requestOfflinePackDownload() {
        guard !sourceLanguage.isAutoDetect else {
            lastErrorMessage = "自動偵測模式會在辨識到文字時自動下載語言包；若想提前下載，請先指定來源語言。"
            return
        }
        lastErrorMessage = nil
        shouldPrepareDownloadOnNextTask = true
        if translationConfig != nil {
            translationConfig?.invalidate()
        } else {
            rebuildSessionConfiguration()
        }
    }

    func refreshLanguagePackStatus() {
        let source = sourceLanguage
        let target = targetLanguage

        if source.isAutoDetect {
            packStatus = .autoDetectMode
            return
        }

        guard let sourceLocale = source.localeLanguage,
              let targetLocale = target.localeLanguage
        else {
            packStatus = .unsupported
            return
        }

        if source.id == target.id {
            packStatus = .unsupported
            return
        }

        packStatus = .checking
        Task { [weak self] in
            let availability = LanguageAvailability()
            let status = await availability.status(from: sourceLocale, to: targetLocale)
            await MainActor.run { [weak self] in
                guard let self else { return }
                switch status {
                case .installed:
                    self.packStatus = .installed
                case .supported:
                    self.packStatus = .needsDownload
                case .unsupported:
                    self.packStatus = .unsupported
                @unknown default:
                    self.packStatus = .needsDownload
                }
            }
        }
    }

    func clearHistory() {
        history.removeAll()
    }

    // MARK: - Translation Session Runner

    /// Long-running translation worker invoked inside SwiftUI's `.translationTask`.
    ///
    /// Keeping this method `nonisolated` ensures the `TranslationSession` instance never
    /// crosses actor boundaries, while staying alive in the background whenever PiP is active.
    nonisolated func runTranslationLoop(
        session: TranslationSession,
        ipcListener: IPCListener,
        pipManager: PiPManager
    ) async {
        let shouldPrepare = await MainActor.run { () -> Bool in
            let flag = self.shouldPrepareDownloadOnNextTask
            self.shouldPrepareDownloadOnNextTask = false
            return flag && !self.sourceLanguage.isAutoDetect
        }

        if shouldPrepare {
            do {
                try await session.prepareTranslation()
                await MainActor.run {
                    self.lastErrorMessage = nil
                    self.refreshLanguagePackStatus()
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    self.lastErrorMessage = "無法下載離線語言包：\(error.localizedDescription)"
                    self.refreshLanguagePackStatus()
                }
            }
        }

        // Translate any queued text that triggered an auto-detect session reconfiguration
        if let queued = await MainActor.run(body: { () -> String? in
            let text = self.pendingAutoText
            self.pendingAutoText = nil
            return text
        }) {
            await translateSingle(queued, using: session, ipcListener: ipcListener, pipManager: pipManager)
        }

        let stream = await MainActor.run { ipcListener.makeOCRStream() }

        for await rawText in stream {
            if Task.isCancelled { break }

            let isAuto = await MainActor.run { self.sourceLanguage.isAutoDetect }
            if isAuto, let detectedID = Self.detectLanguageIdentifier(for: rawText) {
                let needsReconfigure = await MainActor.run { () -> Bool in
                    guard detectedID != self.targetLanguage.id else { return false }
                    if self.activeAutoSourceIdentifier != detectedID {
                        self.activeAutoSourceIdentifier = detectedID
                        self.pendingAutoText = rawText
                        self.translationConfig = TranslationSession.Configuration(
                            source: Locale.Language(identifier: detectedID),
                            target: self.targetLanguage.localeLanguage
                        )
                        return true
                    }
                    return false
                }
                if needsReconfigure {
                    // Exiting allows SwiftUI to launch the newly configured `.translationTask`
                    return
                }
            }

            if Task.isCancelled { break }
            await translateSingle(rawText, using: session, ipcListener: ipcListener, pipManager: pipManager)
        }
    }

    func clearLatestOutput() {
        latestTranslatedText = ""
        lastLatencyMs = 0
        lastErrorMessage = nil
    }

    // MARK: - Private Helpers

    private nonisolated func translateSingle(
        _ rawText: String,
        using session: TranslationSession,
        ipcListener: IPCListener,
        pipManager: PiPManager
    ) async {
        let start = Date()
        await MainActor.run {
            self.isTranslating = true
            self.lastErrorMessage = nil
        }

        do {
            let response = try await session.translate(rawText)
            if Task.isCancelled { return }

            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
            let translated = response.targetText

            await MainActor.run {
                self.isTranslating = false
                self.latestTranslatedText = translated
                self.lastLatencyMs = elapsedMs
                self.lastErrorMessage = nil
                self.appendHistory(original: rawText, translated: translated)
                ipcListener.recordRenderedPiPText(translated)
                pipManager.updateText(translated: translated, original: rawText)
                if self.packStatus == .needsDownload {
                    self.refreshLanguagePackStatus()
                }
            }
        } catch is CancellationError {
            await MainActor.run { self.isTranslating = false }
        } catch {
            let message = error.localizedDescription
            await MainActor.run {
                self.isTranslating = false
                self.lastErrorMessage = "翻譯失敗：\(message)"
                pipManager.updateStatus("翻譯失敗：\(message)")
            }
        }
    }

    private func rebuildSessionConfiguration() {
        activeAutoSourceIdentifier = nil
        pendingAutoText = nil
        refreshLanguagePackStatus()

        if sourceLanguage.id == targetLanguage.id {
            translationConfig = nil
            lastErrorMessage = "來源語言與目標語言不可相同。"
            return
        }

        lastErrorMessage = nil
        translationConfig = TranslationSession.Configuration(
            source: sourceLanguage.localeLanguage,
            target: targetLanguage.localeLanguage
        )
    }

    private func syncOCRLanguages() {
        var updated = ocrSettings
        updated.ocrLanguageCodes = sourceLanguage.ocrLanguageCodes
        ocrSettings = updated
    }

    private func appendHistory(original: String, translated: String) {
        if history.first?.originalText == original && history.first?.translatedText == translated {
            return
        }
        history.insert(
            TranslationRecord(timestamp: Date(), originalText: original, translatedText: translated),
            at: 0
        )
        if history.count > 25 {
            history.removeLast(history.count - 25)
        }
    }

    private nonisolated static func detectLanguageIdentifier(for text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let dominant = recognizer.dominantLanguage else { return nil }
        switch dominant {
        case .english: return "en"
        case .japanese: return "ja"
        case .korean: return "ko"
        case .simplifiedChinese: return "zh-Hans"
        case .traditionalChinese: return "zh-Hant"
        case .french: return "fr"
        case .german: return "de"
        case .spanish: return "es"
        case .italian: return "it"
        case .portuguese: return "pt"
        case .russian: return "ru"
        case .thai: return "th"
        case .vietnamese: return "vi"
        default: return nil
        }
    }
}
