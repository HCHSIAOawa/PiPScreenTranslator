import AVFoundation
import Combine
import Foundation
import Speech

/// On-device continuous speech recognition manager (`AVAudioEngine` + `SFSpeechRecognizer`)
/// for the dedicated Voice Recognition Mode.
///
/// Features:
/// - Prefers Apple's on-device offline speech recognition (`requiresOnDeviceRecognition = true`)
/// - Streams live partial transcripts & debounced sentence commits to the translation pipeline
/// - Automatically rotates recognition tasks every 45 seconds to bypass Apple's 1-minute task cap
/// - Publishes normalized microphone audio level (0...1) for live Liquid Glass waveform animation
@MainActor
final class SpeechRecognitionManager: ObservableObject {
    @Published private(set) var isListening: Bool = false
    @Published private(set) var liveTranscript: String = ""
    @Published private(set) var audioLevel: Float = 0.0
    @Published private(set) var isUsingOnDeviceModel: Bool = false
    @Published private(set) var statusMessage: String = "準備就緒，點擊開始語音翻譯"
    @Published private(set) var errorMessage: String?

    @Published var preferOnDeviceOnly: Bool {
        didSet {
            UserDefaults.standard.set(preferOnDeviceOnly, forKey: Keys.preferOnDeviceOnly)
        }
    }

    @Published var silenceCommitSeconds: Double {
        didSet {
            UserDefaults.standard.set(silenceCommitSeconds, forKey: Keys.silenceCommitSeconds)
        }
    }

    private let audioEngine = AVAudioEngine()
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    private var activeLocaleIdentifier: String = "en-US"
    private var onRecognizedSegment: ((String) -> Void)?

    private var sessionRotationTimer: Timer?
    private var silenceCommitTimer: Timer?
    private var lastSubmittedText: String = ""
    private var lastLiveSubmitTime: Date = .distantPast
    private var isRestartingSession: Bool = false
    private var interruptionObserver: NSObjectProtocol?

    private enum Keys {
        static let preferOnDeviceOnly = "voice_prefer_on_device"
        static let silenceCommitSeconds = "voice_silence_commit_seconds"
    }

    init() {
        if UserDefaults.standard.object(forKey: Keys.preferOnDeviceOnly) != nil {
            self.preferOnDeviceOnly = UserDefaults.standard.bool(forKey: Keys.preferOnDeviceOnly)
        } else {
            self.preferOnDeviceOnly = true
        }
        let savedSilence = UserDefaults.standard.double(forKey: Keys.silenceCommitSeconds)
        self.silenceCommitSeconds = savedSilence >= 0.4 ? min(savedSilence, 2.5) : 0.9

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let typeRaw = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeRaw)
            else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if type == .began, self.isListening {
                    self.stopListening()
                    self.statusMessage = "音訊被系統中斷，已自動暫停收音"
                }
            }
        }
    }

    deinit {
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        sessionRotationTimer?.invalidate()
        silenceCommitTimer?.invalidate()
    }

    // MARK: - Public Controls

    func toggleListening(
        localeIdentifier: String,
        onRecognized: @escaping (String) -> Void
    ) {
        if isListening {
            stopListening()
        } else {
            Task {
                await startListening(localeIdentifier: localeIdentifier, onRecognized: onRecognized)
            }
        }
    }

    func startListening(
        localeIdentifier: String,
        onRecognized: @escaping (String) -> Void
    ) async {
        errorMessage = nil
        activeLocaleIdentifier = localeIdentifier
        onRecognizedSegment = onRecognized

        // 1. Request Speech Recognition permission
        let speechStatus = await requestSpeechAuthorization()
        guard speechStatus == .authorized else {
            errorMessage = "尚未取得語音辨識權限，請到 iOS「設定 → 隱私權與安全性 → 語音辨識」開啟。"
            statusMessage = "缺少語音辨識權限"
            return
        }

        // 2. Request Microphone permission
        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else {
            errorMessage = "尚未取得麥克風權限，請到 iOS「設定 → 隱私權與安全性 → 麥克風」開啟。"
            statusMessage = "缺少麥克風權限"
            return
        }

        // 3. Configure recognizer for requested language
        let locale = Locale(identifier: localeIdentifier)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            errorMessage = "目前無法使用此語言（\(localeIdentifier)）的系統語音辨識，請確認 iOS 聽寫功能已開啟。"
            statusMessage = "語音辨識器不可用"
            return
        }
        speechRecognizer = recognizer

        do {
            try AudioSessionCoordinator.setMicrophoneActive(true)
            try beginAudioCaptureAndRecognition(using: recognizer)
            isListening = true
            statusMessage = isUsingOnDeviceModel
                ? "離線語音辨識中（\(localeIdentifier)）"
                : "語音辨識中（\(localeIdentifier)）"
        } catch {
            stopListening()
            errorMessage = "啟動麥克風收音失敗：\(error.localizedDescription)"
            statusMessage = "啟動失敗"
        }
    }

    /// Updates spoken language live if the user switches source language while listening.
    func updateLanguageIfListening(localeIdentifier: String) {
        guard isListening, localeIdentifier != activeLocaleIdentifier else { return }
        guard let callback = onRecognizedSegment else { return }
        stopListening()
        Task {
            await startListening(localeIdentifier: localeIdentifier, onRecognized: callback)
        }
    }

    func stopListening() {
        sessionRotationTimer?.invalidate()
        sessionRotationTimer = nil
        silenceCommitTimer?.invalidate()
        silenceCommitTimer = nil

        isRestartingSession = false
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil

        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)

        isListening = false
        audioLevel = 0.0
        lastSubmittedText = ""
        statusMessage = "已停止語音辨識"

        // Restore playback-only PiP session so microphone indicator turns off immediately
        try? AudioSessionCoordinator.setMicrophoneActive(false)
    }

    func clearTranscript() {
        liveTranscript = ""
        lastSubmittedText = ""
        errorMessage = nil
    }

    /// Checks whether the device supports offline on-device speech recognition for a locale.
    func supportsOfflineSpeech(for localeIdentifier: String) -> Bool {
        SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))?.supportsOnDeviceRecognition ?? false
    }

    // MARK: - Private Recognition Lifecycle

    private func beginAudioCaptureAndRecognition(using recognizer: SFSpeechRecognizer) throws {
        tearDownRecognitionTaskOnly()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true

        if preferOnDeviceOnly && recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
            isUsingOnDeviceModel = true
        } else {
            // Gracefully allow system speech recognition if the user disabled offline-only mode
            // or if the device's offline dictation asset isn't downloaded yet.
            request.requiresOnDeviceRecognition = false
            isUsingOnDeviceModel = false
        }

        recognitionRequest = request
        lastSubmittedText = ""
        lastLiveSubmitTime = .distantPast

        let inputNode = audioEngine.inputNode
        inputNode.removeTap(onBus: 0)

        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            throw NSError(
                domain: "SpeechRecognitionManager",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "找不到有效的麥克風輸入格式"]
            )
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self, weak request] buffer, _ in
            request?.append(buffer)
            let rms = Self.computeNormalizedLevel(from: buffer)
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                // Smooth meter for fluid Liquid Glass waveform animation
                self.audioLevel = (self.audioLevel * 0.65) + (rms * 0.35)
            }
        }

        audioEngine.prepare()
        if !audioEngine.isRunning {
            try audioEngine.start()
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }

                if let result {
                    let transcript = result.bestTranscription.formattedString
                        .trimmingCharacters(in: .whitespacesAndNewlines)

                    if !transcript.isEmpty {
                        self.liveTranscript = transcript
                        self.handleTranscriptUpdate(transcript, isFinal: result.isFinal)
                    }

                    if result.isFinal {
                        self.rotateRecognitionSession()
                        return
                    }
                }

                if let error {
                    // Expected cancellation during manual stop or 45s seamless session rotation
                    if self.isRestartingSession { return }
                    let nsError = error as NSError
                    // Code 1110 = "No speech detected"; seamlessly keep listening!
                    if nsError.code == 1110 || nsError.code == 216 || nsError.code == 203 {
                        self.rotateRecognitionSession()
                    } else {
                        self.errorMessage = "語音辨識中斷：\(error.localizedDescription)"
                        self.rotateRecognitionSession()
                    }
                }
            }
        }

        // Proactively rotate every 45 seconds to bypass Apple's 1-minute continuous recognition limit
        sessionRotationTimer?.invalidate()
        sessionRotationTimer = Timer.scheduledTimer(withTimeInterval: 45.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rotateRecognitionSession()
            }
        }
    }

    private func rotateRecognitionSession() {
        guard isListening, !isRestartingSession, let recognizer = speechRecognizer else { return }
        isRestartingSession = true

        // Commit any un-emitted tail transcript before rotating
        let pending = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pending.isEmpty, pending != lastSubmittedText {
            emitForTranslation(pending)
        }

        tearDownRecognitionTaskOnly()

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, self.isListening else { return }
            self.isRestartingSession = false
            do {
                try self.beginAudioCaptureAndRecognition(using: recognizer)
            } catch {
                self.stopListening()
                self.errorMessage = "語音續接失敗：\(error.localizedDescription)"
            }
        }
    }

    private func tearDownRecognitionTaskOnly() {
        sessionRotationTimer?.invalidate()
        sessionRotationTimer = nil
        silenceCommitTimer?.invalidate()
        silenceCommitTimer = nil

        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
    }

    private func handleTranscriptUpdate(_ transcript: String, isFinal: Bool) {
        // Keep only the most recent ~160 chars in long monologues so PiP stays crisp and readable
        let displaySlice: String
        if transcript.count > 180 {
            displaySlice = String(transcript.suffix(180))
        } else {
            displaySlice = transcript
        }

        if isFinal {
            silenceCommitTimer?.invalidate()
            emitForTranslation(displaySlice)
            return
        }

        // Stream live translation updates every 0.75s when text meaningfully grew
        let now = Date()
        let grewEnough = abs(displaySlice.count - lastSubmittedText.count) >= 3
        if grewEnough && now.timeIntervalSince(lastLiveSubmitTime) >= 0.75 {
            emitForTranslation(displaySlice)
        }

        // Also schedule a silence commit so the final few words always translate cleanly after pause
        silenceCommitTimer?.invalidate()
        silenceCommitTimer = Timer.scheduledTimer(
            withTimeInterval: silenceCommitSeconds,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                let latest = self.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                let slice = latest.count > 180 ? String(latest.suffix(180)) : latest
                if !slice.isEmpty, slice != self.lastSubmittedText {
                    self.emitForTranslation(slice)
                }
            }
        }
    }

    private func emitForTranslation(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        guard !TextSimilarity.isSimilar(cleaned, lastSubmittedText, threshold: 0.96) else { return }

        lastSubmittedText = cleaned
        lastLiveSubmitTime = Date()
        onRecognizedSegment?(cleaned)
    }

    private func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private nonisolated static func computeNormalizedLevel(from buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }

        var sum: Float = 0
        for i in 0..<frameLength {
            let sample = channelData[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(frameLength))
        // Convert to perceptual 0...1 range
        let db = 20 * log10(max(rms, 0.000_01))
        let normalized = (db + 50) / 50
        return min(max(normalized, 0), 1)
    }
}
