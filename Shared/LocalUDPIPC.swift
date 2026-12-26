import Foundation
import Network

/// UDP datagram payload sent from Broadcast Upload Extension to Main App (`127.0.0.1:54321`).
public struct LocalUDPPacket: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case ocr
        case state
        case syncSettings
    }

    public let kind: Kind
    public let text: String?
    public let active: Bool?
    public let statusMessage: String?
    public let memoryMB: Double?
    public let timestamp: Double

    public init(
        kind: Kind,
        text: String? = nil,
        active: Bool? = nil,
        statusMessage: String? = nil,
        memoryMB: Double? = nil,
        timestamp: Double = Date().timeIntervalSince1970
    ) {
        self.kind = kind
        // Clamp text length so encoded JSON stays safely below single UDP datagram limits
        if let text, text.count > 2000 {
            self.text = String(text.prefix(2000))
        } else {
            self.text = text
        }
        self.active = active
        self.statusMessage = statusMessage
        self.memoryMB = memoryMB
        self.timestamp = timestamp
    }
}

/// Optional UDP reply sent back by the Main App to synchronize live `OCRSettings`
/// (selected OCR language, ROI region, interval, recognition mode) without App Groups.
public struct LocalUDPReply: Codable, Sendable {
    public let ok: Bool
    public let settings: OCRSettingsPayload

    public init(ok: Bool, settings: OCRSettingsPayload) {
        self.ok = ok
        self.settings = settings
    }
}

/// Lightweight Apple `Network` framework UDP sender used inside the Broadcast Upload Extension.
///
/// Sends JSON datagrams to `127.0.0.1:54321`, optionally captures the Main App's live
/// `OCRSettings` reply on the same UDP socket, and automatically cancels within 350 ms
/// so memory usage stays well below ReplayKit's 50 MB extension limit.
public final class LocalUDPSender: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.piptranslator.udp.sender", qos: .userInitiated)
    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port

    public init(
        host: String = SharedConfig.udpHost,
        port: UInt16 = SharedConfig.udpPort
    ) {
        self.host = NWEndpoint.Host(host)
        self.port = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: 54321)
    }

    public func send(
        _ packet: LocalUDPPacket,
        onSettingsReply: (@Sendable (OCRSettingsPayload) -> Void)? = nil
    ) {
        guard let data = try? JSONEncoder().encode(packet) else { return }

        let connection = NWConnection(host: host, port: port, using: .udp)

        // Guarantee cleanup even if the Main App isn't running or doesn't reply
        let timeoutWork = DispatchWorkItem { [weak connection] in
            connection?.cancel()
        }
        queue.asyncAfter(deadline: .now() + 0.35, execute: timeoutWork)

        if let onSettingsReply {
            connection.receiveMessage { replyData, _, _, _ in
                timeoutWork.cancel()
                if let replyData,
                   let reply = try? JSONDecoder().decode(LocalUDPReply.self, from: replyData)
                {
                    onSettingsReply(reply.settings)
                }
                connection.cancel()
            }
        }

        connection.start(queue: queue)
        connection.send(content: data, completion: .contentProcessed { error in
            if error != nil || onSettingsReply == nil {
                timeoutWork.cancel()
                connection.cancel()
            }
        })
    }
}
