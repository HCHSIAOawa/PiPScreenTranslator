import SwiftUI
import Translation

struct ContentView: View {
    @EnvironmentObject private var pipManager: PiPManager
    @EnvironmentObject private var ipcListener: IPCListener
    @EnvironmentObject private var translationController: TranslationController
    @EnvironmentObject private var speechManager: SpeechRecognitionManager
    @Environment(\.scenePhase) private var scenePhase

    @Namespace private var modeGlassNamespace
    @Namespace private var roiGlassNamespace

    @State private var activeMode: TranslationInputMode = .screen
    @State private var showSettings = false
    @State private var broadcastTriggerToken = 0
    @State private var customTestInput = ""
    @State private var copiedRecordID: UUID?

    private var extensionBundleID: String {
        SharedConfig.resolveBroadcastExtensionBundleID()
    }

    /// Spoken locale used by `SFSpeechRecognizer` in Voice Mode.
    /// If the user selected Auto-Detect in Screen Mode, defaults cleanly to English (`en-US`).
    private var effectiveVoiceLanguage: LanguageOption {
        translationController.sourceLanguage.isAutoDetect
            ? .english
            : translationController.sourceLanguage
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidGlassBackdrop(mode: activeMode)

                ScrollView {
                    VStack(spacing: 18) {
                        modeSwitcherBar
                        pipPreviewCard
                        languageSelectionCard

                        if activeMode == .screen {
                            screenModeSection
                                .transition(.asymmetric(
                                    insertion: .opacity.combined(with: .move(edge: .leading)),
                                    removal: .opacity
                                ))
                        } else {
                            voiceModeSection
                                .transition(.asymmetric(
                                    insertion: .opacity.combined(with: .move(edge: .trailing)),
                                    removal: .opacity
                                ))
                        }

                        liveOutputCard

                        if !translationController.history.isEmpty {
                            historyCard
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("離線 PiP 翻譯")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("設定與診斷")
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
            ipcListener.setScreenModeActive(activeMode == .screen)
            ipcListener.updateLiveOCRSettings(translationController.ocrSettings)
            ipcListener.startListenerIfNeeded()
        }
        .onChange(of: activeMode) { _, newMode in
            handleModeSwitch(to: newMode)
        }
        .onChange(of: translationController.sourceLanguage) { _, _ in
            if activeMode == .voice {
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

    // MARK: - Mode Switching Logic

    private func handleModeSwitch(to newMode: TranslationInputMode) {
        switch newMode {
        case .screen:
            if speechManager.isListening {
                speechManager.stopListening()
            }
            ipcListener.setScreenModeActive(true)
            pipManager.updateStatus("螢幕辨識模式已就緒")
        case .voice:
            ipcListener.setScreenModeActive(false)
            // Voice recognition requires an explicit spoken language (cannot use nil auto-detect)
            if translationController.sourceLanguage.isAutoDetect {
                translationController.sourceLanguage = .english
            }
            pipManager.updateStatus("語音辨識模式已就緒")
        }
    }

    // MARK: - 0. Floating Liquid Glass Mode Switcher (Screen vs Voice)

    private var modeSwitcherBar: some View {
        AdaptiveGlassGroup(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(TranslationInputMode.allCases) { mode in
                    let isSelected = (activeMode == mode)
                    Button {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                            activeMode = mode
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: mode.systemImage)
                                .font(.subheadline.weight(.semibold))
                            Text(mode.title)
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(isSelected ? .white : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .padding(.horizontal, 14)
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

    // MARK: - 1. Live PiP Preview Card (Frosted Glass)

    private var pipPreviewCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("子母畫面即時預覽", systemImage: "pip.fill")
                    .font(.headline)
                Spacer()
                statusBadge(
                    text: pipManager.isPiPActive ? "PiP 運作中" : "待機",
                    color: pipManager.isPiPActive ? .green : .secondary
                )
            }

            let ratio = pipManager.style.aspectPreset.renderSize.width
                / pipManager.style.aspectPreset.renderSize.height

            PiPLayerView(displayLayer: pipManager.displayLayer) {
                pipManager.rerenderCurrentContent()
            }
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: 152)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
            )

            // Mode-aware live telemetry pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if activeMode == .screen {
                        telemetryPill(
                            icon: ipcListener.isBroadcastActive ? "record.circle.fill" : "record.circle",
                            text: ipcListener.isBroadcastActive ? "螢幕錄影中" : "未錄影",
                            tint: ipcListener.isBroadcastActive ? .red : .secondary
                        )

                        telemetryPill(
                            icon: ipcListener.isUDPListening ? "bolt.horizontal.circle.fill" : "exclamationmark.triangle.fill",
                            text: ipcListener.isUDPListening ? "UDP :\(SharedConfig.udpPort) 就緒" : "UDP 啟動中",
                            tint: ipcListener.isUDPListening ? .green : .orange
                        )

                        if ipcListener.extensionMemoryMB > 0 {
                            telemetryPill(
                                icon: "memorychip",
                                text: String(format: "%.1f MB", ipcListener.extensionMemoryMB),
                                tint: ipcListener.extensionMemoryMB < 38 ? .blue : .orange
                            )
                        }
                    } else {
                        telemetryPill(
                            icon: speechManager.isListening ? "mic.fill" : "mic.slash",
                            text: speechManager.isListening ? "麥克風收音中" : "語音待機",
                            tint: speechManager.isListening ? .pink : .secondary
                        )

                        let offlineReady = speechManager.supportsOfflineSpeech(
                            for: effectiveVoiceLanguage.speechLocaleIdentifier
                        )
                        telemetryPill(
                            icon: offlineReady ? "iphone.radiowaves.left.and.right" : "cloud",
                            text: offlineReady ? "支援本機離線語音" : "系統語音辨識",
                            tint: offlineReady ? .green : .blue
                        )
                    }
                }
            }

            if activeMode == .screen,
               ipcListener.isBroadcastActive,
               ipcListener.isMainAppInForeground
            {
                Label(
                    "主 App 在前景時會自動暫停螢幕 OCR（防遞迴）；切到遊戲或影片 App 即刻開始即時翻譯。",
                    systemImage: "info.circle.fill"
                )
                .font(.caption)
                .foregroundStyle(.blue)
            }

            if activeMode == .screen, let listenerError = ipcListener.listenerErrorMessage {
                Text("本機 UDP 監聽失敗：\(listenerError)。若系統跳出區域網路權限提示，請點選「允許」。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if let pipError = pipManager.lastErrorMessage {
                Text(pipError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frostedCard(cornerRadius: 28)
    }

    // MARK: - 2. Language Pair & Offline Pack Card

    private var languageSelectionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(activeMode == .voice ? "語音與翻譯語言" : "離線翻譯語言", systemImage: "globe")
                    .font(.headline)
                Spacer()
                if activeMode == .voice {
                    Text(effectiveVoiceLanguage.speechLocaleIdentifier)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(.thinMaterial))
                }
            }

            AdaptiveGlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    Menu {
                        ForEach(activeMode == .voice ? LanguageOption.allTargets : LanguageOption.allSources) { lang in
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
                            title: activeMode == .voice ? "聆聽語音" : "來源文字",
                            value: (activeMode == .voice
                                ? effectiveVoiceLanguage.displayName
                                : translationController.sourceLanguage.displayName)
                        )
                        .interactiveLiquidGlassRect(cornerRadius: 22)
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
                            translationController.swapLanguages()
                        }
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .interactiveLiquidGlassCircle()
                    }
                    .buttonStyle(.plain)
                    .disabled(translationController.sourceLanguage.isAutoDetect)
                    .opacity(translationController.sourceLanguage.isAutoDetect ? 0.45 : 1.0)
                    .accessibilityLabel("交換來源與目標語言")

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
                            title: "目標譯文",
                            value: translationController.targetLanguage.displayName
                        )
                        .interactiveLiquidGlassRect(cornerRadius: 22)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Offline language pack status & pre-download Liquid Glass trigger
            HStack(spacing: 8) {
                Image(systemName: packStatusIcon)
                    .foregroundStyle(packStatusColor)
                Text(translationController.packStatus.label)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                if translationController.packStatus == .needsDownload {
                    Button {
                        translationController.requestOfflinePackDownload()
                    } label: {
                        Text("下載語言包")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .interactiveLiquidGlassCapsule(tint: .orange)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let error = translationController.lastErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .frostedCard(cornerRadius: 28)
    }

    // MARK: - 3A. Screen OCR Mode Controls (Completely Separated)

    private var screenModeSection: some View {
        VStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 14) {
                Label("螢幕辨識啟動步驟", systemImage: "rectangle.dashed.badge.record")
                    .font(.headline)

                AdaptiveGlassGroup(spacing: 12) {
                    VStack(spacing: 12) {
                        pipActionButton(stepPrefix: "1.")

                        // Step 2: ReplayKit Screen Broadcast
                        HStack(spacing: 12) {
                            Button {
                                broadcastTriggerToken += 1
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: ipcListener.isBroadcastActive ? "stop.circle.fill" : "sparkles.tv.fill")
                                        .font(.title2.weight(.semibold))
                                        .foregroundStyle(ipcListener.isBroadcastActive ? .red : .blue)
                                        .frame(width: 46, height: 46)
                                        .background(
                                            Circle().fill(
                                                (ipcListener.isBroadcastActive ? Color.red : Color.blue).opacity(0.16)
                                            )
                                        )

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(ipcListener.isBroadcastActive ? "2. 停止螢幕畫面辨識" : "2. 開始螢幕畫面翻譯")
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text("點擊此卡或右側按鈕 → 選「開始直播」，切到遊戲即翻")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .padding(.vertical, 14)
                                .padding(.leading, 14)
                                .padding(.trailing, 6)
                                .interactiveLiquidGlassRect(
                                    cornerRadius: 24,
                                    tint: ipcListener.isBroadcastActive ? .red.opacity(0.28) : nil
                                )
                            }
                            .buttonStyle(.plain)

                            BroadcastPickerView(
                                preferredExtension: extensionBundleID,
                                triggerToken: $broadcastTriggerToken
                            )
                            .frame(width: 54, height: 54)
                            .interactiveLiquidGlassCircle(
                                tint: ipcListener.isBroadcastActive ? .red : .blue
                            )
                        }
                    }
                }
            }
            .frostedCard(cornerRadius: 28)

            quickROICard
        }
    }

    // MARK: - 3B. Voice Speech Recognition Mode Controls (Completely Separated)

    private var voiceModeSection: some View {
        VStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("語音即時翻譯", systemImage: "waveform.and.mic")
                        .font(.headline)
                    Spacer()
                    if speechManager.isListening {
                        statusBadge(
                            text: speechManager.isUsingOnDeviceModel ? "離線收音中" : "收音中",
                            color: .pink
                        )
                    }
                }

                AdaptiveGlassGroup(spacing: 12) {
                    VStack(spacing: 12) {
                        pipActionButton(stepPrefix: "1.")

                        // Step 2: Big Interactive Liquid Glass Microphone Button + Live Waveform
                        Button {
                            ipcListener.setScreenModeActive(false)
                            speechManager.toggleListening(
                                localeIdentifier: effectiveVoiceLanguage.speechLocaleIdentifier
                            ) { recognizedText in
                                ipcListener.submitVoiceText(recognizedText)
                            }
                        } label: {
                            HStack(spacing: 14) {
                                ZStack {
                                    Circle()
                                        .fill(Color.white.opacity(0.22))
                                        .frame(width: 50, height: 50)
                                        .scaleEffect(speechManager.isListening ? (1.0 + CGFloat(speechManager.audioLevel) * 0.25) : 1.0)
                                        .animation(.easeOut(duration: 0.12), value: speechManager.audioLevel)

                                    Image(systemName: speechManager.isListening ? "stop.fill" : "mic.fill")
                                        .font(.title2.weight(.bold))
                                        .foregroundStyle(.white)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(speechManager.isListening ? "2. 停止語音收音翻譯" : "2. 開始語音收音翻譯")
                                        .font(.body.weight(.semibold))
                                    Text(speechManager.isListening
                                        ? speechManager.statusMessage
                                        : "收錄周圍外語或對話，即時離線轉文字並推送至 PiP")
                                        .font(.caption)
                                        .opacity(0.92)
                                }
                                Spacer(minLength: 4)
                            }
                            .foregroundStyle(.white)
                            .padding(16)
                            .interactiveLiquidGlassRect(
                                cornerRadius: 24,
                                tint: speechManager.isListening ? .pink : .purple
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Live audio waveform visualizer
                VoiceWaveformBar(
                    level: speechManager.audioLevel,
                    isActive: speechManager.isListening
                )
                .frame(height: 36)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frostedWell(cornerRadius: 18)

                // Voice silence commit cadence pills (Liquid Glass Capsules)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("停頓斷句靈敏度")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "停頓 %.1f 秒送出", speechManager.silenceCommitSeconds))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    AdaptiveGlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            voiceCadenceChip(title: "極速 0.6s", value: 0.6)
                            voiceCadenceChip(title: "標準 0.9s", value: 0.9)
                            voiceCadenceChip(title: "長句 1.5s", value: 1.5)
                        }
                    }
                }

                if let voiceError = speechManager.errorMessage {
                    Text(voiceError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Text("提示：先啟動「1. 子母畫面 (PiP)」再點「2. 開始語音收音翻譯」，切到其他 App 或看電腦／電視影片時，手機會在背景持續收音並將譯文即時顯示於懸浮窗。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frostedCard(cornerRadius: 28)
        }
    }

    // MARK: - Shared PiP Action Button (Native Liquid Glass)

    private func pipActionButton(stepPrefix: String) -> some View {
        Button {
            ipcListener.updateLiveOCRSettings(translationController.ocrSettings)
            ipcListener.startListenerIfNeeded()
            pipManager.togglePiP()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: pipManager.isPiPActive ? "pip.exit" : "pip.enter")
                    .font(.title2.weight(.semibold))
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(Color.white.opacity(0.22)))

                VStack(alignment: .leading, spacing: 3) {
                    Text(pipManager.isPiPActive
                        ? "\(stepPrefix) 關閉子母畫面 (PiP)"
                        : "\(stepPrefix) 啟動子母畫面 (PiP)")
                        .font(.body.weight(.semibold))
                    Text(pipManager.isPiPActive
                        ? "懸浮字幕窗運作中，背景保活已啟動"
                        : "先開啟懸浮字幕窗，切出 App 後仍能持續即時翻譯")
                        .font(.caption)
                        .opacity(0.92)
                }
                Spacer(minLength: 4)
            }
            .foregroundStyle(.white)
            .padding(16)
            .interactiveLiquidGlassRect(
                cornerRadius: 24,
                tint: pipManager.isPiPActive ? .orange : .blue
            )
        }
        .buttonStyle(.plain)
    }

    private func voiceCadenceChip(title: String, value: Double) -> some View {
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
                .padding(.vertical, 9)
                .padding(.horizontal, 10)
                .interactiveLiquidGlassCapsule(tint: selected ? .purple : nil)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4. Quick OCR Region Selector (Screen Mode Only)

    private var quickROICard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("OCR 辨識區域", systemImage: "viewfinder")
                    .font(.headline)
                Spacer()
                Text(String(format: "每 %.1fs 抽幀", translationController.ocrSettings.captureInterval))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                AdaptiveGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(OCRROIPreset.allCases) { preset in
                            let selected = translationController.ocrSettings.roiPreset == preset
                            Button {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                                    var updated = translationController.ocrSettings
                                    updated.roiPreset = preset
                                    translationController.ocrSettings = updated
                                }
                                if preset == .custom {
                                    showSettings = true
                                }
                            } label: {
                                Text(preset.displayName)
                                    .font(.subheadline.weight(selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? .white : .primary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .interactiveLiquidGlassCapsule(tint: selected ? .blue : nil)
                                    .adaptiveGlassID(preset.id, in: roiGlassNamespace)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Text("建議將 PiP 懸浮窗拖到辨識區域之外（例如選「下方字幕區」時把小窗放螢幕上方），辨識最乾淨且不遮擋原文。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frostedCard(cornerRadius: 28)
    }

    // MARK: - 5. Live Output & Quick Test Card

    private var liveOutputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(activeMode == .voice ? "即時語音與譯文" : "即時辨識與測試", systemImage: "text.bubble")
                    .font(.headline)
                Spacer()
                if translationController.lastLatencyMs > 0 {
                    Text("\(translationController.lastLatencyMs) ms")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if !currentOriginalPreview.isEmpty || !translationController.latestTranslatedText.isEmpty {
                    Button {
                        ipcListener.clearLatestOCR()
                        speechManager.clearTranscript()
                        translationController.clearLatestOutput()
                    } label: {
                        Text("清空")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .interactiveLiquidGlassCapsule()
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(activeMode == .voice ? "語音即時逐字稿" : "原文 (OCR)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(currentOriginalPreview.isEmpty
                        ? (activeMode == .voice ? "尚未偵測到語音內容" : "尚未收到螢幕文字")
                        : currentOriginalPreview)
                        .font(.subheadline)
                        .foregroundStyle(currentOriginalPreview.isEmpty ? .tertiary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 36, maxHeight: 106)
                .padding(12)
                .frostedWell(cornerRadius: 20)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("離線譯文")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(translationController.latestTranslatedText.isEmpty
                        ? "等待翻譯結果..."
                        : translationController.latestTranslatedText)
                        .font(.body.weight(.medium))
                        .foregroundStyle(translationController.latestTranslatedText.isEmpty ? .tertiary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 36, maxHeight: 106)
                .padding(12)
                .frostedWell(cornerRadius: 20)
            }

            // Local simulation test bar (Liquid Glass Capsule input & button)
            AdaptiveGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    TextField("輸入測試句子或留空用範例句", text: $customTestInput)
                        .font(.subheadline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frostedWell(cornerRadius: 20)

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
                                    .frame(width: 64)
                            } else {
                                Text("測試翻譯")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .interactiveLiquidGlassCapsule(tint: activeMode.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frostedCard(cornerRadius: 28)
    }

    private var currentOriginalPreview: String {
        if activeMode == .voice && !speechManager.liveTranscript.isEmpty {
            return speechManager.liveTranscript
        }
        return ipcListener.latestOCRText
    }

    // MARK: - 6. History Card

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("最近翻譯紀錄", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                Spacer()
                Button {
                    translationController.clearHistory()
                } label: {
                    Text("清除")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .interactiveLiquidGlassCapsule()
                }
                .buttonStyle(.plain)
            }

            AdaptiveGlassGroup(spacing: 10) {
                VStack(spacing: 10) {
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
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(record.originalText)
                                        .font(.caption)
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
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(13)
                            .interactiveLiquidGlassRect(cornerRadius: 20)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frostedCard(cornerRadius: 28)
    }

    // MARK: - UI Helpers

    private func languageButtonLabel(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity)
    }

    private func statusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(color.opacity(0.18)))
            .overlay(Capsule().strokeBorder(color.opacity(0.35), lineWidth: 0.8))
            .foregroundStyle(color)
    }

    private func telemetryPill(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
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

    private let multipliers: [CGFloat] = [
        0.35, 0.58, 0.82, 0.65, 1.0, 0.90, 0.72, 0.96, 0.80, 0.54, 0.68, 0.40
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<multipliers.count, id: \.self) { index in
                let dynamicHeight = isActive
                    ? max(6, CGFloat(level) * 32 * multipliers[index] + 5)
                    : 6

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: isActive
                                ? [.pink, .purple, .indigo]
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
