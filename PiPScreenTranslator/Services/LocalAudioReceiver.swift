import AVFoundation
import Foundation
import Network

/// Localhost UDP audio receiver (`127.0.0.1:54322`) that receives 16 kHz mono Int16 PCM
/// datagrams streamed from the ReplayKit Broadcast Upload Extension (`.audioApp`) and
/// converts them into Float32 `AVAudioPCMBuffer` instances ready for `SFSpeechAudioBufferRecognitionRequest`.
///
/// Works even when the iPhone is completely muted (0% volume), requiring ZERO microphone access.
final class LocalAudioReceiver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.piptranslator.udp.audio.receiver", qos: .userInteractive)
    private let stateLock = NSLock()

    private var listener: NWListener?
    private var activeConnection: NWConnection?
    private var cachedFormat: AVAudioFormat?
    private var cachedSampleRate: Double = 0
    private var ready: Bool = false

    var isReady: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return ready
    }

    func start(
        port rawPort: UInt16 = SharedConfig.audioUDPPort,
        onStateChange: @escaping @Sendable (Bool, String?) -> Void,
        onAudioBuffer: @escaping @Sendable (AVAudioPCMBuffer, Float) -> Void
    ) {
        stop()

        guard let port = NWEndpoint.Port(rawValue: rawPort) else {
            onStateChange(false, "無效的音訊連接埠：\(rawPort)")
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
                self.acceptConnection(connection, onAudioBuffer: onAudioBuffer)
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
        let oldListener = listener
        let oldConnection = activeConnection
        listener = nil
        activeConnection = nil
        ready = false
        stateLock.unlock()

        oldConnection?.cancel()
        oldListener?.cancel()
    }

    // MARK: - Persistent UDP Flow Reader

    private func acceptConnection(
        _ connection: NWConnection,
        onAudioBuffer: @escaping @Sendable (AVAudioPCMBuffer, Float) -> Void
    ) {
        stateLock.lock()
        let previous = activeConnection
        activeConnection = connection
        stateLock.unlock()

        previous?.cancel()
        connection.start(queue: queue)
        receiveNextMessage(on: connection, onAudioBuffer: onAudioBuffer)
    }

    private func receiveNextMessage(
        on connection: NWConnection,
        onAudioBuffer: @escaping @Sendable (AVAudioPCMBuffer, Float) -> Void
    ) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else {
                connection.cancel()
                return
            }

            if let data, !data.isEmpty,
               let (pcmBuffer, rmsLevel) = self.decodePCMDatagram(data)
            {
                onAudioBuffer(pcmBuffer, rmsLevel)
            }

            if error == nil, self.isCurrentConnection(connection) {
                self.receiveNextMessage(on: connection, onAudioBuffer: onAudioBuffer)
            } else {
                connection.cancel()
            }
        }
    }

    private func isCurrentConnection(_ connection: NWConnection) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeConnection === connection
    }

    private func setReady(_ value: Bool) {
        stateLock.lock()
        ready = value
        stateLock.unlock()
    }

    // MARK: - Packet Decoding ("PCM1" + sampleRate LE + Int16 LE Mono -> Float32 AVAudioPCMBuffer)

    private func decodePCMDatagram(_ data: Data) -> (AVAudioPCMBuffer, Float)? {
        guard data.count >= 10 else { return nil }

        let pcmByteCount = data.count - 8
        guard pcmByteCount >= 2, pcmByteCount % 2 == 0 else { return nil }

        return data.withUnsafeBytes { rawBuf -> (AVAudioPCMBuffer, Float)? in
            guard let bytes = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return nil }

            // Validate 4-byte magic header "PCM1"
            let magic = SharedConfig.audioPacketMagic
            guard bytes[0] == magic[0],
                  bytes[1] == magic[1],
                  bytes[2] == magic[2],
                  bytes[3] == magic[3]
            else {
                return nil
            }

            let rawRate = UInt32(bytes[4])
                | (UInt32(bytes[5]) << 8)
                | (UInt32(bytes[6]) << 16)
                | (UInt32(bytes[7]) << 24)
            let sampleRate = Double(min(max(rawRate, 8_000), 48_000))

            let format: AVAudioFormat
            if let existing = cachedFormat, cachedSampleRate == sampleRate {
                format = existing
            } else {
                guard let created = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: sampleRate,
                    channels: 1,
                    interleaved: false
                ) else {
                    return nil
                }
                cachedFormat = created
                cachedSampleRate = sampleRate
                format = created
            }

            let frameCount = pcmByteCount / 2
            guard let pcmBuffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(frameCount)
            ),
            let channelData = pcmBuffer.floatChannelData?[0]
            else {
                return nil
            }

            pcmBuffer.frameLength = AVAudioFrameCount(frameCount)

            var sumSquares: Float = 0
            for i in 0..<frameCount {
                let offset = 8 + (i * 2)
                let lo = UInt16(bytes[offset])
                let hi = UInt16(bytes[offset + 1])
                let sampleInt16 = Int16(bitPattern: lo | (hi << 8))
                let sampleFloat = Float(sampleInt16) / 32768.0
                channelData[i] = sampleFloat
                sumSquares += sampleFloat * sampleFloat
            }

            let rms = sqrt(sumSquares / Float(frameCount))
            let db = 20 * log10(max(rms, 0.000_01))
            let normalizedLevel = min(max((db + 50) / 50, 0), 1)
            return (pcmBuffer, normalizedLevel)
        }
    }
}
