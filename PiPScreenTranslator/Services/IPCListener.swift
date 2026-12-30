import Combine
import Foundation
import Network

/// Thread-safe snapshot box allowing `LocalOCRReceiver`'s UDP queue to reply with the latest
/// `OCRSettingsPayload` (including foreground OCR pause & internal app audio stream flags)
/// synchronously without blocking `@MainActor`.
private final class ThreadSafeSettingsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var settings: OCRSettings
    private var pauseOCR: Bool
    private var streamAppAudio: Bool

    init(_ initial: OCRSettings, pauseOCR: Bool, streamAppAudio: Bool) {
        self.settings = initial
        self.pauseOCR = pauseOCR
        self.streamAppAudio = streamAppAudio
    }

    func updateSettings(_ newSettings: OCRSettings) {
        lock.lock()
        settings = newSettings
        lock.unlock()
    }

    func updateCaptureFlags(pauseOCR: Bool, streamAppAudio: Bool) {
        lock.lock()
        self.pauseOCR = pauseOCR
        self.streamAppAudio = streamAppAudio
        lock.unlock()
    }

    func snapshot() -> OCRSettingsPayload {
        lock.lock()
        defer { lock.unlock() }
        return OCRSettingsPayload(
            from: settings,
            pauseOCR: pauseOCR,
            streamAppAudio: streamAppAudio
        )
    }
}

/// Apple `Network` framework UDP listener receiving OCR & broadcast state packets from the
/// Broadcast Upload Extension on localhost port `54321` — requiring zero App Group entitlements.
final class LocalOCRReceiver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.piptranslator.udp.listener", qos: .userInitiated)
    private let stateLock = NSLock()
    private var listener: NWListener?
    private var ready: Bool = false

    var isReady: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return ready
    }

    func start(
        port rawPort: UInt16 = SharedConfig.udpPort,
        onStateChange: @escaping @Sendable (Bool, String?) -> Void,
        onPacket: @escaping @Sendable (LocalUDPPacket) -> LocalUDPReply
    ) {
        stop()

        guard let port = NWEndpoint.Port(rawValue: rawPort) else {
            onStateChange(false, "無效的 UDP 連接埠：\(rawPort)")
            return
        }

        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true

        do {
            let newListener = try NWListener(using: params, on: port)

            newListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.setReady(true)
                    onStateChange(true, nil)
                case .failed(let error):
                    self?.setReady(false)
                    onStateChange(false, error.localizedDescription)
                    newListener.cancel()
                case .cancelled:
                    self?.setReady(false)
                    onStateChange(false, nil)
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                guard let self else {
                    connection.cancel()
                    return
                }
                connection.start(queue: self.queue)
                connection.receiveMessage { data, _, _, _ in
                    guard let data, !data.isEmpty else {
                        connection.cancel()
                        return
                    }

                    let packet: LocalUDPPacket?
                    if let decoded = try? JSONDecoder().decode(LocalUDPPacket.self, from: data) {
                        packet = decoded
                    } else if let plainText = String(data: data, encoding: .utf8) {
                        packet = LocalUDPPacket(kind: .ocr, text: plainText, active: true)
                    } else {
                        packet = nil
                    }

                    guard let packet else {
                        connection.cancel()
                        return
                    }

                    let reply = onPacket(packet)
                    if let replyData = try? JSONEncoder().encode(reply) {
                        connection.send(content: replyData, completion: .contentProcessed { _ in
                            connection.cancel()
                        })
                    } else {
                        connection.cancel()
                    }
                }
            }

            stateLock.lock()
            listener = newListener
            stateLock.unlock()

            newListener.start(queue: queue)
        } catch {
            setReady(false)
            onStateChange(false, error.localizedDescription)
        }
    }

    func stop() {
        stateLock.lock()
        let activeListener = listener
        listener = nil
        ready = false
        stateLock.unlock()

        activeListener?.cancel()
    }

    private func setReady(_ value: Bool) {
        stateLock.lock()
        ready = value
        stateLock.unlock()
    }
}

/// Coordinates the Main App's localhost UDP control/OCR receiver (`127.0.0.1:54321`), bridging
/// incoming OCR or Voice text into an `AsyncStream<String>` for SwiftUI's `.translationTask`,
/// and syncing active capture mode flags (`pauseOCR`, `streamAppAudio`) back to the Extension.
@MainActor
final class IPCListener: ObservableObject {
    @Published private(set) var latestOCRText: String = ""
    @Published private(set) var lastOCRDate: Date?
    @Published private(set) var isBroadcastActive: Bool = false
    @Published private(set) var isExtensionStreamingAudio: Bool = false
    @Published private(set) var broadcastStatusMessage: String = "尚未開始"
    @Published private(set) var extensionMemoryMB: Double = 0
    @Published private(set) var isUDPListening: Bool = false
    @Published private(set) var listenerErrorMessage: String?
    @Published private(set) var receivedPacketCount: Int = 0
    @Published private(set) var isMainAppInForeground: Bool = true
    @Published private(set) var isScreenModeActive: Bool = true
    @Published private(set) var isMediaAudioModeActive: Bool = false

    private var streamContinuations: [UUID: AsyncStream<String>.Continuation] = [:]
    private let settingsBox = ThreadSafeSettingsBox(.default, pauseOCR: true, streamAppAudio: false)
    private let receiver = LocalOCRReceiver()

    private var recentPiPOutputs: [String] = [
        "準備好了，切去別的畫面就會自動翻譯",
        "螢幕翻譯已就緒",
        "影片語音已就緒（靜音也能翻）",
        "真實收音已就緒",
        "翻譯失敗"
    ]
    private var lastFilteredOCRText: String = ""

    init() {
        startListenerIfNeeded()
    }

    deinit {
        receiver.stop()
    }

    /// Updates foreground state so the Extension automatically pauses Screen OCR while viewing
    /// the Main App's own UI, preventing recursive self-translation loops.
    func setForegroundState(_ inForeground: Bool) {
        isMainAppInForeground = inForeground
        syncEffectiveFlags()
        if !inForeground && isScreenModeActive {
            lastFilteredOCRText = ""
        }
    }

    /// Synchronizes which ReplayKit capture path the Broadcast Extension should run.
    func setActiveModes(screenOCR: Bool, mediaAudio: Bool) {
        isScreenModeActive = screenOCR
        isMediaAudioModeActive = mediaAudio
        if !mediaAudio {
            isExtensionStreamingAudio = false
        }
        syncEffectiveFlags()
        if screenOCR {
            lastFilteredOCRText = ""
        }
    }

    private func syncEffectiveFlags() {
        settingsBox.updateCaptureFlags(
            pauseOCR: isMainAppInForeground || !isScreenModeActive,
            streamAppAudio: isMediaAudioModeActive
        )
    }

    /// Updates the live OCR settings returned to the Broadcast Extension on every UDP packet.
    func updateLiveOCRSettings(_ settings: OCRSettings) {
        settingsBox.updateSettings(settings)
    }

    /// Records text currently rendered inside the PiP subtitle window so any accidental
    /// re-capture of the floating PiP bar is stripped before translation.
    func recordRenderedPiPText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentPiPOutputs.insert(trimmed, at: 0)
        if recentPiPOutputs.count > 6 {
            recentPiPOutputs.removeLast(recentPiPOutputs.count - 6)
        }
    }

    /// Clears the displayed OCR preview text.
    func clearLatestOCR() {
        latestOCRText = ""
        lastFilteredOCRText = ""
    }

    /// Starts (or restarts) the `NWListener` UDP receiver on port `54321`.
    func startListenerIfNeeded() {
        if receiver.isReady {
            isUDPListening = true
            listenerErrorMessage = nil
            return
        }

        let box = settingsBox
        receiver.start(
            port: SharedConfig.udpPort,
            onStateChange: { [weak self] listening, errorText in
                Task { @MainActor [weak self] in
                    self?.isUDPListening = listening
                    if let errorText {
                        self?.listenerErrorMessage = errorText
                    } else if listening {
                        self?.listenerErrorMessage = nil
                    }
                }
            },
            onPacket: { [weak self] packet in
                let currentSettings = box.snapshot()
                Task { @MainActor [weak self] in
                    self?.handleIncomingPacket(packet)
                }
                return LocalUDPReply(ok: true, settings: currentSettings)
            }
        )
    }

    /// Creates an `AsyncStream` yielding the newest OCR or Voice strings (dropping stale
    /// intermediate updates if input outpaces translation via `.bufferingNewest(1)`).
    func makeOCRStream() -> AsyncStream<String> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            self.streamContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.streamContinuations.removeValue(forKey: id)
                }
            }
        }
    }

    /// Feeds a recognized speech segment (Voice Mode) into the offline translation pipeline.
    func submitVoiceText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        latestOCRText = trimmed
        lastOCRDate = Date()
        emitToStreams(trimmed)
    }

    /// Feeds a manual test string through the exact same translation pipeline as live input.
    func submitManualText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        latestOCRText = trimmed
        lastOCRDate = Date()
        emitToStreams(trimmed)
    }

    // MARK: - Private Packet Handling

    private func handleIncomingPacket(_ packet: LocalUDPPacket) {
        receivedPacketCount += 1

        if let mem = packet.memoryMB, mem > 0 {
            extensionMemoryMB = mem
        }
        if let active = packet.active {
            isBroadcastActive = active
            if !active {
                isExtensionStreamingAudio = false
            }
        }
        if let audioStreaming = packet.audioStreaming {
            isExtensionStreamingAudio = audioStreaming
        }
        if let status = packet.statusMessage, !status.isEmpty {
            broadcastStatusMessage = status
        }

        // Ignore Screen OCR packets whenever in Voice Mode or viewing our own Main App
        guard isScreenModeActive, !isMainAppInForeground else { return }

        if packet.kind == .ocr, let raw = packet.text {
            let cleaned = OCRTextFilter.stripSelfEcho(
                from: raw,
                recentPiPOutputs: recentPiPOutputs
            )
            guard !cleaned.isEmpty else { return }

            let threshold = settingsBox.snapshot().similarityThreshold
            if !lastFilteredOCRText.isEmpty,
               TextSimilarity.isSimilar(cleaned, lastFilteredOCRText, threshold: threshold)
            {
                return
            }

            lastFilteredOCRText = cleaned
            latestOCRText = cleaned
            lastOCRDate = Date(timeIntervalSince1970: packet.timestamp)
            emitToStreams(cleaned)
        }
    }

    private func emitToStreams(_ text: String) {
        for continuation in streamContinuations.values {
            continuation.yield(text)
        }
    }
}
