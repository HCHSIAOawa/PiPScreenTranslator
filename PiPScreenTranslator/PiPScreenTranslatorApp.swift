import SwiftUI

@main
struct PiPScreenTranslatorApp: App {
    @StateObject private var pipManager = PiPManager()
    @StateObject private var ipcListener = IPCListener()
    @StateObject private var translationController = TranslationController()
    @StateObject private var speechManager = SpeechRecognitionManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(pipManager)
                .environmentObject(ipcListener)
                .environmentObject(translationController)
                .environmentObject(speechManager)
        }
    }
}
