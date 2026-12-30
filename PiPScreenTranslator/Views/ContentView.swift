import SwiftUI
import Translation

struct ContentView: View {
    @EnvironmentObject private var pipManager: PiPManager
    @EnvironmentObject private var ipcListener: IPCListener
    @EnvironmentObject private var translationController: TranslationController
    @EnvironmentObject private var speechManager: SpeechRecognitionManager
    @Environment(\.scenePhase) private var scenePhase

    @Namespace private var modeGlassNamespace
    @Namespace private var shapeGlassNamespace
    @Namespace private var roiGlassNamespace

    @State private var activeMode: TranslationInputMode = .screen
    @State private var showSettings = false
    @State private var broadcastTriggerToken = 0
    @State private var customTestInput = ""
    @State private var copiedRecordID: UUID?
    @State private var dragStartRatio: Double?

    private var extensionBundleID: String {
        SharedConfig.resolveBroadcastExtensionBundleID()
    }

    /// Spoken locale used by `SFSpeechRecognizer` in both Media Audio and Real Mic modes.
    private var effectiveVoiceLanguage: LanguageOption {
        translationController.sourceLanguage.isAutoDetect
            ? .english
            : translationController.sourceLanguage
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    modeSwitcherBar
                    pipPreviewCard
                    languageSelectionCard

                    switch activeMode {
                    case .screen:
                        screenModeSection
                            .transition(.opacity)
                    case .mediaAudio:
                        mediaAudioModeSection
                            .transition(.opacity)
                    case .microphone:
                        microphoneModeSection
                            .transition(.opacity)
                    }

                    liveOutputCard

                    if !translationController.history.isEmpty {
                        historyCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .background { LiquidGlassBackdrop(mode: activeMode) }
            .navigationTitle("懸浮翻譯")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("更多設定")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsSheetView(activeMode: activeMode)
                    .presentationCornerRadius(32)
            }
        }
        // Attach Apple's on-device TranslationSession to the root view lifecycle
        .translationTask(translationController.translationConfig) { session in
            await translationController.runTranslationLoop(
                session: session,
                ipcListener: ipcListener,
                pipManager: pipManager
            )
        }
        .onAppear {
            ipcListener.setForegroundState(true)
            ipcListener.setActiveModes(
                screenOCR: activeMode == .screen,
                mediaAudio: activeMode == .mediaAudio
            )
            ipcListener.updateLiveOCRSettings(translationController.ocrSettings)
            ipcListener.startListenerIfNeeded()
        }
        .onChange(of: activeMode) { _, newMode in
            handleModeSwitch(to: newMode)
        }
        .onChange(of: ipcListener.isBroadcastActive) { _, isActive in
            // Auto-arm or cleanly stop muted video speech recognition when ReplayKit broadcast toggles
            if activeMode == .mediaAudio {
                if isActive {
                    Task {
                        await armMediaAudioRecognizer()
                    }
                } else if speechManager.isListeningToMediaAudio {
                    speechManager.stopListening()
                }
            }
        }
        .onChange(of: translationController.sourceLanguage) { _, _ in
            if activeMode.isVoiceMode {
                speechManager.updateLanguageIfListening(
                    localeIdentifier: effectiveVoiceLanguage.speechLocaleIdentifier
                )
            }
        }
        .onChange(of: translationController.ocrSettings) { _, newSettings in
            ipcListener.updateLiveOCRSettings(newSettings)
        }
        .onChange(of: scenePhase) { _, newPhase in
            ipcListener.setForegroundState(newPhase == .active)
            if newPhase == .active {
                ipcListener.startListenerIfNeeded()
                ipcListener.updateLiveOCRSettings(translationController.ocrSettings)
                translationController.refreshLanguagePackStatus()
                pipManager.rerenderCurrentContent()
            }
        }
    }

    // MARK: - 3-Mode Switching Logic

    private func handleModeSwitch(to newMode: TranslationInputMode) {
        switch newMode {
        case .screen:
            if speechManager.isListening {
                speechManager.stopListening()
            }
            ipcListener.setActiveModes(screenOCR: true, mediaAudio: false)
            pipManager.updateStatus("螢幕翻譯已就緒")

        case .mediaAudio:
            if speechManager.isListeningToMicrophone {
                speechManager.stopListening()
            }
            ipcListener.setActiveModes(screenOCR: false, mediaAudio: true)
            if translationController.sourceLanguage.isAutoDetect {
                translationController.sourceLanguage = .english
            }
            pipManager.updateStatus("影片語音已就緒（靜音也能翻）")
            if ipcListener.isBroadcastActive {
                Task {
                    await armMediaAudioRecognizer()
                }
            }

        case .microphone:
            if speechManager.isListeningToMediaAudio {
                speechManager.stopListening()
            }
            ipcListener.setActiveModes(screenOCR: false, mediaAudio: false)
            if translationController.sourceLanguage.isAutoDetect {
                translationController.sourceLanguage = .english
            }
            pipManager.updateStatus("真實收音已就緒")
        }
    }

    @discardableResult
    private func armMediaAudioRecognizer() async -> Bool {
        ipcListener.setActiveModes(screenOCR: false, mediaAudio: true)
        return await speechManager.startMediaAudioListening(
            localeIdentifier: effectiveVoiceLanguage.speechLocaleIdentifier
        ) { recognizedText in
            ipcListener.submitVoiceText(recognizedText)
        }
    }

    // MARK: - 0. 3-Tab Floating Liquid Glass Mode Switcher

    private var modeSwitcherBar: some View {
        AdaptiveGlassGroup(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(TranslationInputMode.allCases) { mode in
                    let isSelected = (activeMode == mode)
                    Button {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            activeMode = mode
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: mode.systemImage)
                                .font(.caption.weight(.semibold))
                            Text(mode.title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(isSelected ? .white : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 6)
                        .interactiveLiquidGlassCapsule(
                            tint: isSelected ? mode.accentColor : nil
                        )
                        .adaptiveGlassID(mode.id, in: modeGlassNamespace)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 1. Live Resizable Floating Window Preview Card

    private var pipPreviewCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("小窗預覽", systemImage: "pip.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                statusBadge(
                    text: pipManager.isPiPActive ? "小窗開啟中" : "未開啟",
                    color: pipManager.isPiPActive ? .green : .secondary
                )
            }

            // Live preview box whose border & drag handle hug the exact dynamic PiP aspect ratio
            let ratio = CGFloat(pipManager.style.aspectRatio)
            ZStack {
                PiPLayerView(displayLayer: pipManager.displayLayer) {
                    pipManager.rerenderCurrentContent()
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                )
                .overlay(alignment: .bottomTrailing) {
                    resizeCornerHandle
                }
                .aspectRatio(ratio, contentMode: .fit)
            }
            .frame(maxWidth: .infinity, minHeight: 78, maxHeight: 130)

            // Free floating-window shape & size controls
            VStack(spacing: 8) {
                AdaptiveGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(PiPAspectPreset.allCases) { preset in
                            let selected = pipManager.style.matchedPreset == preset
                            Button {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                                    pipManager.setAspectRatio(preset.aspectRatio)
                                }
                                pipManager.commitStyleRerender()
                            } label: {
                                Text(preset.displayName)
                                    .font(.caption.weight(selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? .white : .primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .interactiveLiquidGlassCapsule(
                                        tint: selected ? activeMode.accentColor : nil
                                    )
                                    .adaptiveGlassID(preset.id, in: shapeGlassNamespace)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text("較高")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Slider(
                        value: Binding(
                            get: { pipManager.style.aspectRatio },
                            set: { pipManager.setAspectRatio($0) }
                        ),
                        in: PiPStyleSettings.minAspectRatio...PiPStyleSettings.maxAspectRatio,
                        step: 0.05
                    ) { editing in
                        if !editing {
                            pipManager.commitStyleRerender()
                        }
                    }
                    .tint(activeMode.accentColor)

                    Text("較扁")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frostedWell(cornerRadius: 14)
            }

            // Mode-aware plain status pills
            HStack(spacing: 8) {
                switch activeMode {
                case .screen:
                    telemetryPill(
                        icon: ipcListener.isBroadcastActive ? "record.circle.fill" : "record.circle",
                        text: ipcListener.isBroadcastActive ? "讀取畫面中" : "未開始讀畫面",
                        tint: ipcListener.isBroadcastActive ? .red : .secondary
                    )
                    telemetryPill(
                        icon: ipcListener.isUDPListening ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                        text: ipcListener.isUDPListening ? "本機連線正常" : "連線準備中",
                        tint: ipcListener.isUDPListening ? .green : .orange
                    )

                case .mediaAudio:
                    let receiving = speechManager.isReceivingMediaAudioPackets || ipcListener.isExtensionStreamingAudio
                    telemetryPill(
                        icon: receiving ? "waveform.circle.fill" : "speaker.slash.circle",
                        text: receiving ? "正在聽影片聲音" : (ipcListener.isBroadcastActive ? "等影片播放中" : "未連接畫面"),
                        tint: receiving ? .teal : (ipcListener.isBroadcastActive ? .blue : .secondary)
                    )
                    telemetryPill(
                        icon: "speaker.slash.fill",
                        text: "靜音也能辨識",
                        tint: .mint
                    )

                case .microphone:
                    telemetryPill(
                        icon: speechManager.isListeningToMicrophone ? "mic.fill" : "mic.slash",
                        text: speechManager.isListeningToMicrophone ? "麥克風收音中" : "未收音",
                        tint: speechManager.isListeningToMicrophone ? .pink : .secondary
                    )
                    let offlineReady = speechManager.supportsOfflineSpeech(
                        for: effectiveVoiceLanguage.speechLocaleIdentifier
                    )
                    telemetryPill(
                        icon: offlineReady ? "iphone.radiowaves.left.and.right" : "waveform",
                        text: offlineReady ? "可離線收音" : "系統收音",
                        tint: offlineReady ? .green : .blue
                    )
                }
                Spacer(minLength: 0)
            }

            Text("小窗打開後，雙指捏合就能隨意放大縮小，點兩下也能切換大小；拖拉右下角或滑桿可即時改形狀。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if activeMode == .screen,
               ipcListener.isBroadcastActive,
               ipcListener.isMainAppInForeground
            {
                Label(
                    "切到遊戲或影片畫面後，就會自動開始翻譯。",
                    systemImage: "info.circle.fill"
                )
                .font(.caption)
                .foregroundStyle(.blue)
            }

            if (activeMode == .screen || activeMode == .mediaAudio),
               let listenerError = ipcListener.listenerErrorMessage
            {
                Text("本機連線異常：\(listenerError)。如果跳出區域網路權限提示，請點「允許」。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if let pipError = pipManager.lastErrorMessage {
                Text(pipError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frostedCard(cornerRadius: 24)
    }

    /// Bottom-right interactive Liquid Glass corner grip that reshapes the preview & live PiP window on drag.
    private var resizeCornerHandle: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .interactiveLiquidGlassCircle(tint: activeMode.accentColor)
            .padding(6)
            .contentShape(Rectangle().inset(by: -8))
            .accessibilityLabel("拖拉調整小窗形狀")
            .highPriorityGesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let start = dragStartRatio ?? pipManager.style.aspectRatio
                        if dragStartRatio == nil {
                            dragStartRatio = start
                        }
                        let delta = Double((value.translation.width - value.translation.height) / 140.0)
                        pipManager.setAspectRatio(start + delta)
                    }
                    .onEnded { _ in
                        dragStartRatio = nil
                        pipManager.commitStyleRerender()
                    }
            )
    }

    // MARK: - 2. Language Pair Card

    private var languageSelectionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("翻譯語言", systemImage: "globe")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: packStatusIcon)
                        .foregroundStyle(packStatusColor)
                    Text(translationController.packStatus.label)
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
            }

            AdaptiveGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(activeMode.isVoiceMode ? LanguageOption.allTargets : LanguageOption.allSources) { lang in
                            Button {
                                translationController.sourceLanguage = lang
                            } label: {
                                if lang.id == translationController.sourceLanguage.id {
                                    Label(lang.displayName, systemImage: "checkmark")
                                } else {
                                    Text(lang.displayName)
                                }
                            }
                        }
                    } label: {
                        languageButtonLabel(
                            title: sourceLanguagePromptTitle,
                            value: (activeMode.isVoiceMode
                                ? effectiveVoiceLanguage.displayName
                                : translationController.sourceLanguage.displayName)
                        )
                        .interactiveLiquidGlassRect(cornerRadius: 18)
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
                            translationController.swapLanguages()
                        }
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 38, height: 38)
                            .interactiveLiquidGlassCircle()
                    }
                    .buttonStyle(.plain)
                    .disabled(translationController.sourceLanguage.isAutoDetect)
                    .opacity(translationController.sourceLanguage.isAutoDetect ? 0.4 : 1.0)
                    .accessibilityLabel("互換語言")

                    Menu {
                        ForEach(LanguageOption.allTargets) { lang in
                            Button {
                                translationController.targetLanguage = lang
                            } label: {
                                if lang.id == translationController.targetLanguage.id {
                                    Label(lang.displayName, systemImage: "checkmark")
                                } else {
                                    Text(lang.displayName)
                                }
                            }
                        }
                    } label: {
                        languageButtonLabel(
                            title: "翻成什麼",
                            value: translationController.targetLanguage.displayName
                        )
                        .interactiveLiquidGlassRect(cornerRadius: 18)
                    }
                    .buttonStyle(.plain)
                }
            }

            if translationController.packStatus == .needsDownload {
                Button {
                    translationController.requestOfflinePackDownload()
                } label: {
                    Label("點此下載離線語言包（免網路也能翻）", systemImage: "icloud.and.arrow.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .interactiveLiquidGlassCapsule(tint: .orange)
                }
                .buttonStyle(.plain)
            }

            if let error = translationController.lastErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frostedCard(cornerRadius: 24)
    }

    private var sourceLanguagePromptTitle: String {
        switch activeMode {
        case .screen: return "畫面語言"
        case .mediaAudio: return "影片語言"
        case .microphone: return "收音語言"
        }
    }

    // MARK: - 3A. Mode 1: Screen Text (OCR) Controls

    private var screenModeSection: some View {
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 11) {
                Label("開始翻譯螢幕文字", systemImage: "text.viewfinder")
                    .font(.subheadline.weight(.semibold))

                AdaptiveGlassGroup(spacing: 10) {
                    VStack(spacing: 10) {
                        pipActionButton(stepPrefix: "1.")

                        HStack(spacing: 10) {
                            Button {
                                ipcListener.setActiveModes(screenOCR: true, mediaAudio: false)
                                broadcastTriggerToken += 1
                            } label: {
                                HStack(spacing: 11) {
                                    Image(systemName: ipcListener.isBroadcastActive ? "stop.circle.fill" : "sparkles.tv.fill")
                                        .font(.title3.weight(.semibold))
                                        .foregroundStyle(ipcListener.isBroadcastActive ? .red : .blue)
                                        .frame(width: 40, height: 40)
                                        .background(
                                            Circle().fill(
                                                (ipcListener.isBroadcastActive ? Color.red : Color.blue).opacity(0.16)
                                            )
                                        )

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ipcListener.isBroadcastActive ? "2. 停止讀畫面" : "2. 開始讀畫面文字")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text("點一下選「開始直播」，切去遊戲或文章就能翻")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 2)
                                }
                                .padding(.vertical, 12)
                                .padding(.horizontal, 12)
                                .interactiveLiquidGlassRect(
                                    cornerRadius: 20,
                                    tint: ipcListener.isBroadcastActive ? .red.opacity(0.28) : nil
                                )
                            }
                            .buttonStyle(.plain)

                            BroadcastPickerView(
                                preferredExtension: extensionBundleID,
                                triggerToken: $broadcastTriggerToken
                            )
                            .frame(width: 48, height: 48)
                            .interactiveLiquidGlassCircle(
                                tint: ipcListener.isBroadcastActive ? .red : .blue
                            )
                        }
                    }
                }
            }
            .frostedCard(cornerRadius: 24)

            quickROICard
        }
    }

    // MARK: - 3B. Mode 2: Muted Video / App Internal Audio Controls (Works Even When Muted!)

    private var mediaAudioModeSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("辨識畫面裡的影片語音", systemImage: "play.tv.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                statusBadge(
                    text: speechManager.isReceivingMediaAudioPackets ? "收聽影片中" : "靜音也有效",
                    color: .teal
                )
            }

            AdaptiveGlassGroup(spacing: 10) {
                VStack(spacing: 10) {
                    pipActionButton(stepPrefix: "1.")

                    HStack(spacing: 10) {
                        Button {
                            Task {
                                let ready = await armMediaAudioRecognizer()
                                if ready {
                                    broadcastTriggerToken += 1
                                }
                            }
                        } label: {
                            HStack(spacing: 11) {
                                ZStack {
                                    Circle()
                                        .fill(Color.white.opacity(0.22))
                                        .frame(width: 42, height: 42)
                                        .scaleEffect(speechManager.isReceivingMediaAudioPackets
                                            ? (1.0 + CGFloat(speechManager.audioLevel) * 0.22)
                                            : 1.0)
                                        .animation(.easeOut(duration: 0.12), value: speechManager.audioLevel)

                                    Image(systemName: ipcListener.isBroadcastActive ? "stop.fill" : "captions.bubble.fill")
                                        .font(.title3.weight(.semibold))
                                        .foregroundStyle(.white)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ipcListener.isBroadcastActive ? "2. 停止讀影片聲音" : "2. 開始辨識影片語音")
                                        .font(.subheadline.weight(.semibold))
                                    Text(ipcListener.isBroadcastActive
                                        ? speechManager.statusMessage
                                        : "點一下選「開始直播」，切去影片就算靜音也能翻")
                                        .font(.caption2)
                                        .opacity(0.92)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 2)
                            }
                            .foregroundStyle(.white)
                            .padding(12)
                            .interactiveLiquidGlassRect(
                                cornerRadius: 20,
                                tint: ipcListener.isBroadcastActive ? .red : .teal
                            )
                        }
                        .buttonStyle(.plain)

                        BroadcastPickerView(
                            preferredExtension: extensionBundleID,
                            triggerToken: $broadcastTriggerToken
                        )
                        .frame(width: 48, height: 48)
                        .interactiveLiquidGlassCircle(
                            tint: ipcListener.isBroadcastActive ? .red : .teal
                        )
                    }
                }
            }

            // Live internal video audio waveform (moves even when iPhone is muted!)
            VoiceWaveformBar(
                level: speechManager.isListeningToMediaAudio ? speechManager.audioLevel : 0,
                isActive: speechManager.isReceivingMediaAudioPackets,
                colors: [.teal, .mint, .cyan]
            )
            .frame(height: 30)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frostedWell(cornerRadius: 16)

            // Silence cadence chips
            voiceCadenceSelector(tint: .teal)

            if let voiceError = speechManager.errorMessage {
                Text(voiceError)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Text("直接擷取系統裡面的影片聲音，不用開麥克風，把手機轉靜音或音量調到 0 也能照常辨識翻譯（部分版權加密影音可能無聲）。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frostedCard(cornerRadius: 24)
    }

    // MARK: - 3C. Mode 3: Real Microphone Capture Controls (Completely Separated)

    private var microphoneModeSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("真實環境麥克風收音", systemImage: "mic.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if speechManager.isListeningToMicrophone {
                    statusBadge(
                        text: speechManager.isUsingOnDeviceModel ? "離線收音中" : "收音中",
                        color: .pink
                    )
                }
            }

            AdaptiveGlassGroup(spacing: 10) {
                VStack(spacing: 10) {
                    pipActionButton(stepPrefix: "1.")

                    Button {
                        ipcListener.setActiveModes(screenOCR: false, mediaAudio: false)
                        speechManager.toggleMicrophoneListening(
                            localeIdentifier: effectiveVoiceLanguage.speechLocaleIdentifier
                        ) { recognizedText in
                            ipcListener.submitVoiceText(recognizedText)
                        }
                    } label: {
                        HStack(spacing: 11) {
                            ZStack {
                                Circle()
                                    .fill(Color.white.opacity(0.22))
                                    .frame(width: 42, height: 42)
                                    .scaleEffect(speechManager.isListeningToMicrophone
                                        ? (1.0 + CGFloat(speechManager.audioLevel) * 0.25)
                                        : 1.0)
                                    .animation(.easeOut(duration: 0.12), value: speechManager.audioLevel)

                                Image(systemName: speechManager.isListeningToMicrophone ? "stop.fill" : "mic.fill")
                                    .font(.title3.weight(.bold))
                                    .foregroundStyle(.white)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(speechManager.isListeningToMicrophone ? "2. 停止麥克風收音" : "2. 開始真實收音")
                                    .font(.subheadline.weight(.semibold))
                                Text(speechManager.isListeningToMicrophone
                                    ? speechManager.statusMessage
                                    : "用手機麥克風收錄旁邊講話、電視或電腦的聲音")
                                    .font(.caption2)
                                    .opacity(0.92)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 2)
                        }
                        .foregroundStyle(.white)
                        .padding(12)
                        .interactiveLiquidGlassRect(
                            cornerRadius: 20,
                            tint: speechManager.isListeningToMicrophone ? .pink : .purple
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Live microphone waveform visualizer
            VoiceWaveformBar(
                level: speechManager.isListeningToMicrophone ? speechManager.audioLevel : 0,
                isActive: speechManager.isListeningToMicrophone,
                colors: [.pink, .purple, .indigo]
            )
            .frame(height: 30)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frostedWell(cornerRadius: 16)

            voiceCadenceSelector(tint: .purple)

            if let voiceError = speechManager.errorMessage {
                Text(voiceError)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Text("小提醒：這是用手機麥克風收錄真實聲音的模式，跟「影片語音」完全分開；先開小窗再按開始，切到別的 App 也能繼續聽。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frostedCard(cornerRadius: 24)
    }

    // MARK: - Shared Controls

    private func pipActionButton(stepPrefix: String) -> some View {
        Button {
            ipcListener.updateLiveOCRSettings(translationController.ocrSettings)
            ipcListener.startListenerIfNeeded()
            pipManager.togglePiP()
        } label: {
            HStack(spacing: 11) {
                Image(systemName: pipManager.isPiPActive ? "pip.exit" : "pip.enter")
                    .font(.title3.weight(.semibold))
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(Color.white.opacity(0.22)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(pipManager.isPiPActive
                        ? "\(stepPrefix) 關閉懸浮小窗"
                        : "\(stepPrefix) 開啟懸浮小窗")
                        .font(.subheadline.weight(.semibold))
                    Text(pipManager.isPiPActive
                        ? "小窗已開啟，用兩指捏合就能任意縮放"
                        : "先開小窗，切到別的 App 才看得到翻譯")
                        .font(.caption2)
                        .opacity(0.92)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
            }
            .foregroundStyle(.white)
            .padding(12)
            .interactiveLiquidGlassRect(
                cornerRadius: 20,
                tint: pipManager.isPiPActive ? .orange : .blue
            )
        }
        .buttonStyle(.plain)
    }

    private func voiceCadenceSelector(tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("講完停多久翻一次")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.1f 秒", speechManager.silenceCommitSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            AdaptiveGlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    voiceCadenceChip(title: "快 0.6秒", value: 0.6, tint: tint)
                    voiceCadenceChip(title: "剛好 0.9秒", value: 0.9, tint: tint)
                    voiceCadenceChip(title: "慢 1.5秒", value: 1.5, tint: tint)
                }
            }
        }
    }

    private func voiceCadenceChip(title: String, value: Double, tint: Color) -> some View {
        let selected = abs(speechManager.silenceCommitSeconds - value) < 0.05
        return Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                speechManager.silenceCommitSeconds = value
            }
        } label: {
            Text(title)
                .font(.caption.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? .white : .primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .padding(.horizontal, 8)
                .interactiveLiquidGlassCapsule(tint: selected ? tint : nil)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4. Quick Screen Area Selector (Screen Mode Only)

    private var quickROICard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("只翻哪一塊畫面", systemImage: "viewfinder")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(String(format: "每 %.1f 秒讀一次", translationController.ocrSettings.captureInterval))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                AdaptiveGlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(OCRROIPreset.allCases) { preset in
                            let selected = translationController.ocrSettings.roiPreset == preset
                            Button {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                                    var updated = translationController.ocrSettings
                                    updated.roiPreset = preset
                                    translationController.ocrSettings = updated
                                }
                                if preset == .custom {
                                    showSettings = true
                                }
                            } label: {
                                Text(preset.displayName)
                                    .font(.caption.weight(selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? .white : .primary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .interactiveLiquidGlassCapsule(tint: selected ? .blue : nil)
                                    .adaptiveGlassID(preset.id, in: roiGlassNamespace)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Text("把小窗移到不會擋住字幕的地方，翻譯會更準。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frostedCard(cornerRadius: 24)
    }

    // MARK: - 5. Live Output & Quick Test Card

    private var liveOutputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("翻譯結果", systemImage: "text.bubble")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if !currentOriginalPreview.isEmpty || !translationController.latestTranslatedText.isEmpty {
                    Button {
                        ipcListener.clearLatestOCR()
                        speechManager.clearTranscript()
                        translationController.clearLatestOutput()
                    } label: {
                        Text("清空")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .interactiveLiquidGlassCapsule()
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(originalTranscriptHeader)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(currentOriginalPreview.isEmpty
                        ? "還沒有內容"
                        : currentOriginalPreview)
                        .font(.footnote)
                        .foregroundStyle(currentOriginalPreview.isEmpty ? .tertiary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 30, maxHeight: 88)
                .padding(10)
                .frostedWell(cornerRadius: 16)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("翻出來的結果")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(translationController.latestTranslatedText.isEmpty
                        ? "翻譯會顯示在這裡"
                        : translationController.latestTranslatedText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(translationController.latestTranslatedText.isEmpty ? .tertiary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 30, maxHeight: 88)
                .padding(10)
                .frostedWell(cornerRadius: 16)
            }

            // Quick test bar
            AdaptiveGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    TextField("打一句試翻（留空用範例）", text: $customTestInput)
                        .font(.footnote)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frostedWell(cornerRadius: 16)

                    Button {
                        let sample = customTestInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? translationController.sourceLanguage.samplePhrase
                            : customTestInput
                        ipcListener.submitManualText(sample)
                    } label: {
                        Group {
                            if translationController.isTranslating {
                                ProgressView()
                                    .tint(.white)
                                    .controlSize(.small)
                                    .frame(width: 44)
                            } else {
                                Text("試翻")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .interactiveLiquidGlassCapsule(tint: activeMode.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frostedCard(cornerRadius: 24)
    }

    private var originalTranscriptHeader: String {
        switch activeMode {
        case .screen: return "讀到的畫面文字"
        case .mediaAudio: return "聽到的影片語音"
        case .microphone: return "麥克風聽到的內容"
        }
    }

    private var currentOriginalPreview: String {
        if activeMode.isVoiceMode && !speechManager.liveTranscript.isEmpty {
            return speechManager.liveTranscript
        }
        return ipcListener.latestOCRText
    }

    // MARK: - 6. History Card

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("剛剛翻過的（點一下可複製）", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    translationController.clearHistory()
                } label: {
                    Text("清除")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .interactiveLiquidGlassCapsule()
                }
                .buttonStyle(.plain)
            }

            AdaptiveGlassGroup(spacing: 8) {
                VStack(spacing: 8) {
                    ForEach(translationController.history.prefix(8)) { record in
                        Button {
                            UIPasteboard.general.string = record.translatedText
                            copiedRecordID = record.id
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                if copiedRecordID == record.id {
                                    copiedRecordID = nil
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(record.originalText)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    Spacer()
                                    if copiedRecordID == record.id {
                                        Text("已複製")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.green)
                                    }
                                }
                                Text(record.translatedText)
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(11)
                            .interactiveLiquidGlassRect(cornerRadius: 16)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frostedCard(cornerRadius: 24)
    }

    // MARK: - UI Helpers

    private func languageButtonLabel(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text(value)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
    }

    private func statusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(color.opacity(0.18)))
            .overlay(Capsule().strokeBorder(color.opacity(0.35), lineWidth: 0.8))
            .foregroundStyle(color)
    }

    private func telemetryPill(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(tint.opacity(0.14)))
        .overlay(Capsule().strokeBorder(tint.opacity(0.28), lineWidth: 0.8))
    }

    private var packStatusIcon: String {
        switch translationController.packStatus {
        case .checking: return "hourglass"
        case .installed: return "checkmark.seal.fill"
        case .needsDownload: return "icloud.and.arrow.down"
        case .unsupported: return "xmark.octagon.fill"
        case .autoDetectMode: return "wand.and.stars"
        }
    }

    private var packStatusColor: Color {
        switch translationController.packStatus {
        case .checking: return .secondary
        case .installed: return .green
        case .needsDownload: return .orange
        case .unsupported: return .red
        case .autoDetectMode: return .blue
        }
    }
}

// MARK: - Live Audio Waveform Visualizer (Rounded Capsule Bars)

private struct VoiceWaveformBar: View {
    let level: Float
    let isActive: Bool
    var colors: [Color] = [.pink, .purple, .indigo]

    private let multipliers: [CGFloat] = [
        0.35, 0.58, 0.82, 0.65, 1.0, 0.90, 0.72, 0.96, 0.80, 0.54, 0.68, 0.40
    ]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<multipliers.count, id: \.self) { index in
                let dynamicHeight = isActive
                    ? max(5, CGFloat(level) * 26 * multipliers[index] + 5)
                    : 5

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: isActive
                                ? colors
                                : [Color.secondary.opacity(0.35), Color.secondary.opacity(0.2)],
                            startPoint: .bottom,
                            endPoint: .top
                        )
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: dynamicHeight)
                    .animation(.easeOut(duration: 0.14), value: level)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}
