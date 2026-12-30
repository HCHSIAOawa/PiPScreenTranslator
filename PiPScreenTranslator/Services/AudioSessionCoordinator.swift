import AVFoundation
import Foundation

/// Coordinates `AVAudioSession` across Picture-in-Picture playback and Voice Recognition
/// microphone capture so neither mode accidentally interrupts the other (or background game audio).
@MainActor
enum AudioSessionCoordinator {
    private(set) static var isMicrophoneActive: Bool = false

    static func setMicrophoneActive(_ active: Bool) throws {
        isMicrophoneActive = active
        try applyCurrentSessionConfiguration()
    }

    static func ensurePiPAudioSession() throws {
        try applyCurrentSessionConfiguration()
    }

    private static func applyCurrentSessionConfiguration() throws {
        let session = AVAudioSession.sharedInstance()
        if isMicrophoneActive {
            // Keep BOTH background PiP playback and live microphone capture active simultaneously
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } else {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        }
    }
}
