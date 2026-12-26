import Combine
import Foundation

/// Safe, reference-counted Darwin notification bridge between the ReplayKit Broadcast Upload
/// Extension and the Main App.
///
/// Using a reference type (`final class`) avoids the dangling-pointer bug caused by registering
/// a SwiftUI value-type `View` struct as a `CFNotificationCenter` observer.
@MainActor
final class IPCListener: ObservableObject {
    @Published private(set) var latestOCRText: String = ""
    @Published private(set) var lastOCRDate: Date?
    @Published private(set) var isBroadcastActive: Bool = false
    @Published private(set) var broadcastStatusMessage: String = "尚未開始螢幕錄影"
    @Published private(set) var extensionMemoryMB: Double = 0

    private var streamContinuations: [UUID: AsyncStream<String>.Continuation] = [:]
    private var isRegistered = false

    init() {
        refreshFromSharedDefaults(emitOCR: false)
        registerDarwinObservers()
    }

    deinit {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveEveryObserver(center, observer)
    }

    /// Creates an `AsyncStream` yielding the newest OCR strings (dropping stale intermediate
    /// frames if OCR outpaces translation via `.bufferingNewest(1)`).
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

    /// Feeds a manual test string through the exact same translation pipeline as live OCR.
    func submitManualText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        latestOCRText = trimmed
        lastOCRDate = Date()
        emitToStreams(trimmed)
    }

    /// Re-reads current status values from App Group `UserDefaults`.
    func refreshFromSharedDefaults(emitOCR: Bool) {
        guard let defaults = SharedConfig.sharedDefaults else { return }
        isBroadcastActive = defaults.bool(forKey: SharedKeys.broadcastActive)
        if let status = defaults.string(forKey: SharedKeys.broadcastStatusMessage), !status.isEmpty {
            broadcastStatusMessage = status
        }
        extensionMemoryMB = defaults.double(forKey: SharedKeys.extensionMemoryMB)

        if let raw = defaults.string(forKey: SharedKeys.ocrRawText), !raw.isEmpty {
            let timestamp = defaults.double(forKey: SharedKeys.ocrTimestamp)
            if timestamp > 0 {
                lastOCRDate = Date(timeIntervalSince1970: timestamp)
            }
            if emitOCR {
                latestOCRText = raw
                emitToStreams(raw)
            } else if latestOCRText.isEmpty {
                latestOCRText = raw
            }
        }
    }

    // MARK: - Private Darwin Notification Handling

    private func registerDarwinObservers() {
        guard !isRegistered else { return }
        isRegistered = true

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()

        CFNotificationCenterAddObserver(
            center,
            observer,
            ipcOCRUpdatedCallback,
            SharedConfig.ocrUpdatedNotification as CFString,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            ipcBroadcastStateCallback,
            SharedConfig.broadcastStateNotification as CFString,
            nil,
            .deliverImmediately
        )
    }

    fileprivate func handleOCRNotification() {
        refreshFromSharedDefaults(emitOCR: true)
    }

    fileprivate func handleBroadcastStateNotification() {
        refreshFromSharedDefaults(emitOCR: false)
    }

    private func emitToStreams(_ text: String) {
        for continuation in streamContinuations.values {
            continuation.yield(text)
        }
    }
}

private func ipcOCRUpdatedCallback(
    _ center: CFNotificationCenter?,
    _ observer: UnsafeMutableRawPointer?,
    _ name: CFNotificationName?,
    _ object: UnsafeRawPointer?,
    _ userInfo: CFDictionary?
) {
    guard let observer else { return }
    let listener = Unmanaged<IPCListener>.fromOpaque(observer).takeUnretainedValue()
    Task { @MainActor in
        listener.handleOCRNotification()
    }
}

private func ipcBroadcastStateCallback(
    _ center: CFNotificationCenter?,
    _ observer: UnsafeMutableRawPointer?,
    _ name: CFNotificationName?,
    _ object: UnsafeRawPointer?,
    _ userInfo: CFDictionary?
) {
    guard let observer else { return }
    let listener = Unmanaged<IPCListener>.fromOpaque(observer).takeUnretainedValue()
    Task { @MainActor in
        listener.handleBroadcastStateNotification()
    }
}
