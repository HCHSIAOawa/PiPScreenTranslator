import AVFoundation
import Combine
import Foundation
import Speech

/// Distinguishes the two completely independent voice capture sources:
/// - `.mediaAudio`: Internal app/video digital audio via ReplayKit `.audioApp` -> UDP `:54322`
///   (works even when iPhone is muted / 0% volume; NEVER opens microphone).
/// - `.microphone`: Real ambient / spoken voice via iPhone microphone (`AVAudioEngine`).
enum SpeechInputSource: Equatable, Sendable {
    case none
    case mediaAudio
    case microphone
}

/// On-device continuous speech recognition manager supporting BOTH:
/// 1. **Muted Video / App Audio Mode (`.mediaAudio`)**: receives 16 kHz mono PCM packets from
///    `LocalAudioReceiver` (`127.0.0.1:54322`) and feeds `SFSpeechAudioBufferRecognitionRequest`
///    with lazy task start/resume during video pauses and 45-second seamless rotation.
/// 2. **Real Microphone Mode (`.microphone`)**: captures live external voice via `AVAudioEngine`.
@MainActor
final class SpeechRecognitionManager: ObservableObject {
    @Published private(set) var activeSource: SpeechInputSource = .none
    @Published private(set) var liveTranscript: String = ""
    @Published private(set) var audioLevel: Float = 0.0
    @Published private(set) var isUsingOnDeviceModel: Bool = false
    @Published private(set) var isAudioUDPListening: Bool = false
    @Published private(set) var isReceivingMediaAudioPackets: Bool = false
    @Published private(set) var statusMessage: String = "準備就緒"
    @Published private(set) var errorMessage: String?

    var isListening: Bool { activeSource != .none }
    var isListeningToMediaAudio: Bool { activeSource == .mediaAudio }
    var isListeningToMicrophone: Bool { activeSource == .microphone }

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
    private let localAudioReceiver = LocalAudioReceiver()

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    private var activeLocaleIdentifier: String = "en-US"
    private var onRecognizedSegment: ((String) -> Void)?

    private var sessionRotationTimer: Timer?
    private var silenceCommitTimer: Timer?
    private var mediaSilenceDecayTimer: Timer?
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
                if type == .began, self.activeSource == .microphone {
                    self.stopListening()
                    self.statusMessage = "有來電或其他音訊插播，已先暫停收音"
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
        mediaSilenceDecayTimer?.invalidate()
        localAudioReceiver.stop()
    }

    // MARK: - Mode A: Muted Video / App Internal Audio (ReplayKit .audioApp -> UDP :54322)

    /// Starts listening for internal app/video audio streamed from the Broadcast Upload Extension.
    /// Does NOT request or open the device microphone and works even when volume is 0% / muted.
    @discardableResult
    func startMediaAudioListening(
        localeIdentifier: String,
        onRecognized: @escaping (String) -> Void
    ) async -> Bool {
        // Already running in mediaAudio mode for the same locale -> just update callback
        if activeSource == .mediaAudio, activeLocaleIdentifier == localeIdentifier {
            onRecognizedSegment = onRecognized
            return true
        }

        stopListening()
        errorMessage = nil
        activeLocaleIdentifier = localeIdentifier
        onRecognizedSegment = onRecognized

        // Only Speech Recognition permission is needed (NO microphone!)
        let speechStatus = await requestSpeechAuthorization()
        guard speechStatus == .authorized else {
            errorMessage = "請先到手機「設定 → 隱私權與安全性 → 語音辨識」允許權限。"
            statusMessage = "需要語音辨識權限"
            return false
        }

        let locale = Locale(identifier: localeIdentifier)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            errorMessage = "目前無法辨識這個語言，請確認手機「設定 → 一般 → 鍵盤 → 啟用聽寫」已開啟。"
            statusMessage = "目前無法辨識此語言"
            return false
        }
        speechRecognizer = recognizer

        // Keep pure .playback + .mixWithOthers so PiP stays alive without ducking video audio
        try? AudioSessionCoordinator.setMicrophoneActive(false)

        isUsingOnDeviceModel = preferOnDeviceOnly && recognizer.supportsOnDeviceRecognition
        activeSource = .mediaAudio
        statusMessage = "等待畫面裡的影片聲音..."

        localAudioReceiver.start(
            port: SharedConfig.audioUDPPort,
            onStateChange: { [weak self] listening, errorText in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isAudioUDPListening = listening
                    if let errorText, self.activeSource == .mediaAudio {
                        self.errorMessage = "影片聲音通道異常：\(errorText)"
                    }
                }
            },
            onAudioBuffer: { [weak self] pcmBuffer, rmsLevel in
                Task { @MainActor [weak self] in
                    self?.handleIncomingMediaAudioBuffer(pcmBuffer, level: rmsLevel)
                }
            }
        )

        return true
    }

    // MARK: - Mode B: Real Microphone Capture (AVAudioEngine)

    func toggleMicrophoneListening(
        localeIdentifier: String,
        onRecognized: @escaping (String) -> Void
    ) {
        if activeSource == .microphone {
            stopListening()
        } else {
            Task {
                await startMicrophoneListening(localeIdentifier: localeIdentifier, onRecognized: onRecognized)
            }
        }
    }

    func startMicrophoneListening(
        localeIdentifier: String,
        onRecognized: @escaping (String) -> Void
    ) async {
        stopListening()
        errorMessage = nil
        activeLocaleIdentifier = localeIdentifier
        onRecognizedSegment = onRecognized

        let speechStatus = await requestSpeechAuthorization()
        guard speechStatus == .authorized else {
            errorMessage = "請先到手機「設定 → 隱私權與安全性 → 語音辨識」允許權限。"
            statusMessage = "需要語音辨識權限"
            return
        }

        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else {
            errorMessage = "請先到手機「設定 → 隱私權與安全性 → 麥克風」允許使用麥克風。"
            statusMessage = "需要麥克風權限"
            return
        }

        let locale = Locale(identifier: localeIdentifier)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            errorMessage = "目前無法辨識這個語言，請確認手機「設定 → 一般 → 鍵盤 → 啟用聽寫」已開啟。"
            statusMessage = "目前無法收音"
            return
        }
        speechRecognizer = recognizer

        do {
            try AudioSessionCoordinator.setMicrophoneActive(true)
            activeSource = .microphone
            try beginMicrophoneCaptureAndRecognition(using: recognizer)
            statusMessage = isUsingOnDeviceModel
                ? "正在離線收音..."
                : "正在收音..."
        } catch {
            stopListening()
            errorMessage = "麥克風啟動失敗：\(error.localizedDescription)"
            statusMessage = "啟動失敗"
        }
    }

    // MARK: - Shared Controls

    /// Updates spoken language live if the user switches source language while listening.
    func updateLanguageIfListening(localeIdentifier: String) {
        guard activeSource != .none, localeIdentifier != activeLocaleIdentifier else { return }
        guard let callback = onRecognizedSegment else { return }
        let currentSource = activeSource
        stopListening()
        Task {
            switch currentSource {
            case .mediaAudio:
                _ = await startMediaAudioListening(localeIdentifier: localeIdentifier, onRecognized: callback)
            case .microphone:
                await startMicrophoneListening(localeIdentifier: localeIdentifier, onRecognized: callback)
            case .none:
                break
            }
        }
    }

    func stopListening() {
        let wasMicrophone = (activeSource == .microphone)

        tearDownRecognitionTaskOnly()
        mediaSilenceDecayTimer?.invalidate()
        mediaSilenceDecayTimer = nil

        localAudioReceiver.stop()
        isAudioUDPListening = false
        isReceivingMediaAudioPackets = false

        isRestartingSession = false

        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)

        activeSource = .none
        audioLevel = 0.0
        lastSubmittedText = ""
        statusMessage = "已停止"

        if wasMicrophone {
            // Restore playback-only PiP session so the orange microphone indicator turns off immediately
            try? AudioSessionCoordinator.setMicrophoneActive(false)
        }
    }

    func clearTranscript() {
        liveTranscript = ""
        lastSubmittedText = ""
        errorMessage = nil
    }

    func supportsOfflineSpeech(for localeIdentifier: String) -> Bool {
        SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))?.supportsOnDeviceRecognition ?? false
    }

    // MARK: - Internal Media Audio Buffer Ingestion

    private func handleIncomingMediaAudioBuffer(_ buffer: AVAudioPCMBuffer, level: Float) {
        guard activeSource == .mediaAudio else { return }

        isReceivingMediaAudioPackets = true
        audioLevel = (audioLevel * 0.55) + (level * 0.45)

        // Reset decay timer so waveform rests smoothly when the video pauses
        mediaSilenceDecayTimer?.invalidate()
        mediaSilenceDecayTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeSource == .mediaAudio else { return }
                self.isReceivingMediaAudioPackets = false
                self.audioLevel = 0.0
                self.statusMessage = "等待影片播放聲音..."
            }
        }

        // Lazy spin-up: start recognition task as soon as real audio arrives (avoids idle error 1110)
        if recognitionRequest == nil, !isRestartingSession, let recognizer = speechRecognizer {
            startRecognitionTask(using: recognizer)
            statusMessage = isUsingOnDeviceModel
                ? "正在離線辨識影片語音（靜音也有效）"
                : "正在辨識影片語音（靜音也有效）"
        }

        recognitionRequest?.append(buffer)
    }

    // MARK: - Private Recognition Lifecycle

    private func beginMicrophoneCaptureAndRecognition(using recognizer: SFSpeechRecognizer) throws {
        tearDownRecognitionTaskOnly()

        let request = makeRecognitionRequest(for: recognizer)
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
                guard let self, self.activeSource == .microphone else { return }
                self.audioLevel = (self.audioLevel * 0.65) + (rms * 0.35)
            }
        }

        audioEngine.prepare()
        if !audioEngine.isRunning {
            try audioEngine.start()
        }

        attachRecognitionTask(for: request, using: recognizer)
    }

    private func startRecognitionTask(using recognizer: SFSpeechRecognizer) {
        tearDownRecognitionTaskOnly()
        let request = makeRecognitionRequest(for: recognizer)
        recognitionRequest = request
        lastSubmittedText = ""
        lastLiveSubmitTime = .distantPast
        attachRecognitionTask(for: request, using: recognizer)
    }

    private func makeRecognitionRequest(for recognizer: SFSpeechRecognizer) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true

        if preferOnDeviceOnly && recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
            isUsingOnDeviceModel = true
        } else {
            request.requiresOnDeviceRecognition = false
            isUsingOnDeviceModel = false
        }
        return request
    }

    private func attachRecognitionTask(
        for request: SFSpeechAudioBufferRecognitionRequest,
        using recognizer: SFSpeechRecognizer
    ) {
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, self.activeSource != .none else { return }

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
                    if self.isRestartingSession { return }
                    let nsError = error as NSError

                    // In Media Audio mode, error 1110 (no speech detected during paused video)
                    // simply tears down cleanly and auto-resumes on the next audio packet.
                    if self.activeSource == .mediaAudio && (nsError.code == 1110 || nsError.code == 216 || nsError.code == 203) {
                        self.tearDownRecognitionTaskOnly()
                        return
                    }

                    if nsError.code == 1110 || nsError.code == 216 || nsError.code == 203 {
                        self.rotateRecognitionSession()
                    } else {
                        self.errorMessage = "辨識暫時中斷：\(error.localizedDescription)"
                        self.rotateRecognitionSession()
                    }
                }
            }
        }

        // Proactively rotate every 45 seconds to bypass Apple's 1-minute continuous recognition cap
        sessionRotationTimer?.invalidate()
        sessionRotationTimer = Timer.scheduledTimer(withTimeInterval: 45.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rotateRecognitionSession()
            }
        }
    }

    private func rotateRecognitionSession() {
        guard activeSource != .none, !isRestartingSession, let recognizer = speechRecognizer else { return }
        isRestartingSession = true

        let pending = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pending.isEmpty, pending != lastSubmittedText {
            emitForTranslation(pending)
        }

        tearDownRecognitionTaskOnly()

        let currentSource = activeSource
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard let self, self.activeSource == currentSource else { return }
            self.isRestartingSession = false

            switch currentSource {
            case .microphone:
                do {
                    try self.beginMicrophoneCaptureAndRecognition(using: recognizer)
                } catch {
                    self.stopListening()
                    self.errorMessage = "收音續接失敗：\(error.localizedDescription)"
                }
            case .mediaAudio:
                // Immediately ready for incoming UDP PCM buffers (or spins up on next packet)
                if self.isReceivingMediaAudioPackets {
                    self.startRecognitionTask(using: recognizer)
                }
            case .none:
                break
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
        let displaySlice = transcript.count > 180 ? String(transcript.suffix(180)) : transcript

        if isFinal {
            silenceCommitTimer?.invalidate()
            emitForTranslation(displaySlice)
            return
        }

        let now = Date()
        let grewEnough = abs(displaySlice.count - lastSubmittedText.count) >= 3
        if grewEnough && now.timeIntervalSince(lastLiveSubmitTime) >= 0.75 {
            emitForTranslation(displaySlice)
        }

        silenceCommitTimer?.invalidate()
        silenceCommitTimer = Timer.scheduledTimer(
            withTimeInterval: silenceCommitSeconds,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeSource != .none else { return }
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
        let db = 20 * log10(max(rms, 0.000_01))
        let normalized = (db + 50) / 50
        return min(max(normalized, 0), 1)
    }
}
