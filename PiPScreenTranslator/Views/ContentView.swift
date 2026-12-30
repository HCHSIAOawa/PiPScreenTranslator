import SwiftUI
import Translation

struct ContentView: View {
    @EnvironmentObject private var pipManager: PiPManager
    @EnvironmentObject private var ipcListener: IPCListener
    @EnvironmentObject private var translationController: TranslationController
    @Environment(\.scenePhase) private var scenePhase

    @State private var showSettings = false
    @State private var broadcastTriggerToken = 0
    @State private var customTestInput = ""
    @State private var copiedRecordID: UUID?

    private var extensionBundleID: String {
        SharedConfig.resolveBroadcastExtensionBundleID()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    pipPreviewCard
                    languageSelectionCard
                    workflowActionsCard
                    quickROICard
                    liveOutputCard
                    if !translationController.history.isEmpty {
                        historyCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("離線 PiP 螢幕翻譯")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("設定與診斷")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsSheetView()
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
            ipcListener.updateLiveOCRSettings(translationController.ocrSettings)
            ipcListener.startListenerIfNeeded()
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

    // MARK: - 1. Live PiP Preview Card

    private var pipPreviewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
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
            .frame(maxWidth: .infinity, maxHeight: 160)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)
            )

            // Live system telemetry row
            HStack(spacing: 10) {
                telemetryPill(
                    icon: ipcListener.isBroadcastActive ? "record.circle.fill" : "record.circle",
                    text: ipcListener.isBroadcastActive ? "錄影待命／辨識中" : "未錄影",
                    tint: ipcListener.isBroadcastActive ? .red : .secondary
                )

                telemetryPill(
                    icon: ipcListener.isUDPListening ? "bolt.horizontal.circle.fill" : "exclamationmark.triangle.fill",
                    text: ipcListener.isUDPListening ? "UDP :\(SharedConfig.udpPort) 就緒" : "UDP 監聽啟動中",
                    tint: ipcListener.isUDPListening ? .green : .orange
                )

                if ipcListener.extensionMemoryMB > 0 {
                    telemetryPill(
                        icon: "memorychip",
                        text: String(format: "%.1f MB", ipcListener.extensionMemoryMB),
                        tint: ipcListener.extensionMemoryMB < 38 ? .blue : .orange
                    )
                }

                Spacer(minLength: 0)
            }

            if ipcListener.isBroadcastActive && ipcListener.isMainAppInForeground {
                Label(
                    "本 App 位於前景時會自動暫停 OCR（防止遞迴翻譯自己）；請直接切回遊戲、影片或外語 App，子母畫面就會開始即時翻譯。",
                    systemImage: "info.circle.fill"
                )
                .font(.caption)
                .foregroundStyle(.blue)
            }

            if let listenerError = ipcListener.listenerErrorMessage {
                Text("本機 UDP 監聽失敗：\(listenerError)。若系統跳出區域網路權限提示，請點選「允許」並重新開啟 App。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if let pipError = pipManager.lastErrorMessage {
                Text(pipError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - 2. Language Pair & Offline Pack Card

    private var languageSelectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("離線翻譯語言", systemImage: "globe")
                .font(.headline)

            HStack(spacing: 10) {
                Menu {
                    ForEach(LanguageOption.allSources) { lang in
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
                        title: "來源",
                        value: translationController.sourceLanguage.displayName
                    )
                }

                Button {
                    translationController.swapLanguages()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.body.weight(.semibold))
                        .frame(width: 38, height: 38)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(Circle())
                }
                .disabled(translationController.sourceLanguage.isAutoDetect)
                .opacity(translationController.sourceLanguage.isAutoDetect ? 0.4 : 1.0)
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
                        title: "譯文",
                        value: translationController.targetLanguage.displayName
                    )
                }
            }

            // Offline language pack status & pre-download trigger
            HStack(spacing: 8) {
                Image(systemName: packStatusIcon)
                    .foregroundStyle(packStatusColor)
                Text(translationController.packStatus.label)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                if translationController.packStatus == .needsDownload {
                    Button("下載語言包") {
                        translationController.requestOfflinePackDownload()
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(.top, 2)

            if let error = translationController.lastErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - 3. Two-Step Launch Controls

    private var workflowActionsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("啟動步驟", systemImage: "play.circle.fill")
                .font(.headline)

            // Step 1: Picture-in-Picture
            Button {
                ipcListener.updateLiveOCRSettings(translationController.ocrSettings)
                ipcListener.startListenerIfNeeded()
                pipManager.togglePiP()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: pipManager.isPiPActive ? "pip.exit" : "pip.enter")
                        .font(.title2.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(pipManager.isPiPActive ? "1. 關閉子母畫面 (PiP)" : "1. 啟動子母畫面 (PiP)")
                            .font(.body.weight(.semibold))
                        Text(pipManager.isPiPActive
                            ? "子母畫面已浮動並保持背景翻譯權限"
                            : "先開啟懸浮字幕視窗，切出 App 後不會被系統暫停")
                            .font(.caption)
                            .opacity(0.9)
                    }
                    Spacer()
                }
                .foregroundStyle(.white)
                .padding(14)
                .background(
                    LinearGradient(
                        colors: pipManager.isPiPActive
                            ? [.orange, .red.opacity(0.9)]
                            : [.blue, .indigo],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            // Step 2: ReplayKit Screen Broadcast
            HStack(spacing: 12) {
                Button {
                    broadcastTriggerToken += 1
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: ipcListener.isBroadcastActive ? "stop.circle.fill" : "sparkles.tv.fill")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(ipcListener.isBroadcastActive ? .red : .blue)
                            .frame(width: 44, height: 44)
                            .background(
                                (ipcListener.isBroadcastActive ? Color.red : Color.blue).opacity(0.14)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(ipcListener.isBroadcastActive ? "2. 停止螢幕畫面辨識" : "2. 開始螢幕畫面翻譯")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("點擊右側錄影鈕或此卡片，於系統選單點「開始直播」")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                    }
                }
                .buttonStyle(.plain)

                BroadcastPickerView(
                    preferredExtension: extensionBundleID,
                    triggerToken: $broadcastTriggerToken
                )
                .frame(width: 48, height: 48)
                .background(
                    Circle()
                        .fill(ipcListener.isBroadcastActive ? Color.red : Color.accentColor)
                )
                .clipShape(Circle())
            }
            .padding(14)
            .background(Color(.tertiarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - 4. Quick OCR Region Selector

    private var quickROICard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("OCR 辨識區域", systemImage: "viewfinder")
                    .font(.headline)
                Spacer()
                Text(String(format: "每 %.1fs 抽幀", translationController.ocrSettings.captureInterval))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(OCRROIPreset.allCases) { preset in
                        let selected = translationController.ocrSettings.roiPreset == preset
                        Button {
                            var updated = translationController.ocrSettings
                            updated.roiPreset = preset
                            translationController.ocrSettings = updated
                            if preset == .custom {
                                showSettings = true
                            }
                        } label: {
                            Text(preset.displayName)
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(selected ? Color.accentColor : Color(.tertiarySystemFill))
                                .foregroundStyle(selected ? .white : .primary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Text("建議將 PiP 懸浮窗拖到辨識區域之外（例如選「下方字幕區」時把小窗放螢幕上方），辨識最乾淨且不遮擋原文。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - 5. Live OCR / Translation Output & Quick Test

    private var liveOutputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("即時辨識與測試", systemImage: "text.bubble")
                    .font(.headline)
                Spacer()
                if translationController.lastLatencyMs > 0 {
                    Text("\(translationController.lastLatencyMs) ms")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if !ipcListener.latestOCRText.isEmpty || !translationController.latestTranslatedText.isEmpty {
                    Button("清空") {
                        ipcListener.clearLatestOCR()
                        translationController.clearLatestOutput()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("原文 (OCR)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(ipcListener.latestOCRText.isEmpty ? "尚未收到螢幕文字" : ipcListener.latestOCRText)
                        .font(.subheadline)
                        .foregroundStyle(ipcListener.latestOCRText.isEmpty ? .tertiary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 36, maxHeight: 110)
                .padding(10)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("離線譯文")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(translationController.latestTranslatedText.isEmpty ? "等待翻譯結果..." : translationController.latestTranslatedText)
                        .font(.body.weight(.medium))
                        .foregroundStyle(translationController.latestTranslatedText.isEmpty ? .tertiary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 36, maxHeight: 110)
                .padding(10)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Local simulation test bar (lets user verify offline translation + PiP immediately)
            HStack(spacing: 8) {
                TextField("輸入測試句子或留空用範例句", text: $customTestInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.subheadline)

                Button {
                    let sample = customTestInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? translationController.sourceLanguage.samplePhrase
                        : customTestInput
                    ipcListener.submitManualText(sample)
                } label: {
                    if translationController.isTranslating {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 68)
                    } else {
                        Text("測試翻譯")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - 6. History Card

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("最近翻譯紀錄", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                Spacer()
                Button("清除") {
                    translationController.clearHistory()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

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
                    .padding(10)
                    .background(Color(.tertiarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - UI Helpers

    private func languageButtonLabel(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(Color(.tertiarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func statusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func telemetryPill(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            Text(text)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(tint.opacity(0.12))
        .clipShape(Capsule())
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
