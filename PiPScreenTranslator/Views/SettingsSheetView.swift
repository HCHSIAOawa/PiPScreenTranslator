import SwiftUI

struct SettingsSheetView: View {
    var activeMode: TranslationInputMode = .screen

    @EnvironmentObject private var pipManager: PiPManager
    @EnvironmentObject private var ipcListener: IPCListener
    @EnvironmentObject private var translationController: TranslationController
    @EnvironmentObject private var speechManager: SpeechRecognitionManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                pipAppearanceSection
                voiceSettingsSection
                ocrPerformanceSection
                roiSection
                diagnosticsSection
            }
            .scrollContentBackground(.hidden)
            .background { LiquidGlassBackdrop(mode: activeMode) }
            .navigationTitle("更多設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Text("完成")
                            .fontWeight(.semibold)
                    }
                }
            }
        }
    }

    // MARK: - Floating Window Style & Free Size

    private var pipAppearanceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("小窗形狀（自由調整寬高）")
                    Spacer()
                    Text(aspectDescription(pipManager.style.aspectRatio))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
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
                HStack {
                    Text("比較高（方塊）")
                    Spacer()
                    Text("比較扁（字幕條）")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("字幕字體大小")
                    Spacer()
                    Text("\(Int(pipManager.style.maxFontSize)) pt")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $pipManager.style.maxFontSize, in: 20...52, step: 2)
            }

            Picker("小窗配色", selection: $pipManager.style.theme) {
                ForEach(PiPColorTheme.allCases) { theme in
                    Text(theme.displayName).tag(theme)
                }
            }

            Toggle("同時顯示原文和翻譯", isOn: $pipManager.style.showBilingual)
        } header: {
            Text("懸浮小窗樣式")
        } footer: {
            Text("小窗打開後，隨時可用「兩指捏合」隨意放大縮小，或「點兩下」快速切換大小；這裡的滑桿則可以改變小窗的寬高形狀。")
        }
    }

    // MARK: - Voice Recognition Settings

    private var voiceSettingsSection: some View {
        Section {
            Toggle("盡量用手機離線辨識", isOn: $speechManager.preferOnDeviceOnly)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("講完停頓多久送出翻譯")
                    Spacer()
                    Text(String(format: "%.1f 秒", speechManager.silenceCommitSeconds))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $speechManager.silenceCommitSeconds, in: 0.4...2.5, step: 0.1)
            }

            let localeID = translationController.sourceLanguage.speechLocaleIdentifier
            let offlineSupported = speechManager.supportsOfflineSpeech(for: localeID)
            HStack {
                Text("目前語言離線收音")
                    .font(.subheadline)
                Spacer()
                Text(offlineSupported ? "支援離線" : "使用系統收音")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(offlineSupported ? .green : .secondary)
            }
        } header: {
            Text("語音翻譯設定")
        } footer: {
            Text("語音翻譯會自動接力收音，長對話也不會中斷。")
        }
    }

    // MARK: - Screen Reading Speed & Stability

    private var ocrPerformanceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("多久讀一次畫面")
                    Spacer()
                    Text(String(format: "每 %.1f 秒", translationController.ocrSettings.captureInterval))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(
                    value: Binding(
                        get: { translationController.ocrSettings.captureInterval },
                        set: { newVal in
                            var updated = translationController.ocrSettings
                            updated.captureInterval = (newVal * 10).rounded() / 10
                            translationController.ocrSettings = updated
                        }
                    ),
                    in: 0.4...2.5,
                    step: 0.1
                )
            }

            Picker("辨識方式", selection: Binding(
                get: { translationController.ocrSettings.recognitionMode },
                set: { newMode in
                    var updated = translationController.ocrSettings
                    updated.recognitionMode = newMode
                    translationController.ocrSettings = updated
                }
            )) {
                ForEach(OCRRecognitionMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("文字差不多時略過（防閃爍）")
                    Spacer()
                    Text("\(Int((translationController.ocrSettings.similarityThreshold * 100).rounded()))%")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(
                    value: Binding(
                        get: { translationController.ocrSettings.similarityThreshold },
                        set: { newVal in
                            var updated = translationController.ocrSettings
                            updated.similarityThreshold = newVal
                            translationController.ocrSettings = updated
                        }
                    ),
                    in: 0.70...1.00,
                    step: 0.02
                )
            }
        } header: {
            Text("螢幕翻譯速度與穩定度")
        } footer: {
            Text("讀太快會比較耗電，一般維持 0.8 秒最剛好；文字幾乎沒變時會自動略過，避免字幕一直閃。")
        }
    }

    // MARK: - Screen Capture Region

    private var roiSection: some View {
        Section {
            Picker("翻譯範圍", selection: Binding(
                get: { translationController.ocrSettings.roiPreset },
                set: { newPreset in
                    var updated = translationController.ocrSettings
                    updated.roiPreset = newPreset
                    translationController.ocrSettings = updated
                }
            )) {
                ForEach(OCRROIPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            roiPreviewDiagram(rect: translationController.ocrSettings.effectiveRegionOfInterest)

            if translationController.ocrSettings.roiPreset == .custom {
                roiSlider(
                    title: "左邊距離",
                    value: customROIBinding(\.origin.x),
                    range: 0.0...0.80
                )
                roiSlider(
                    title: "底部距離",
                    value: customROIBinding(\.origin.y),
                    range: 0.0...0.80
                )
                roiSlider(
                    title: "區域寬度",
                    value: customROIBinding(\.size.width),
                    range: 0.15...1.0
                )
                roiSlider(
                    title: "區域高度",
                    value: customROIBinding(\.size.height),
                    range: 0.10...1.0
                )
            }
        } header: {
            Text("只讀畫面哪一塊")
        } footer: {
            Text("只框字幕區或對話框，翻譯會更快更準，也不容易誤讀旁邊的雜字。")
        }
    }

    // MARK: - Advanced Status (Technical Diagnostics tucked away here)

    private var diagnosticsSection: some View {
        Section {
            diagnosticRow(
                title: "畫面傳輸狀態",
                value: ipcListener.isUDPListening
                    ? "正常運作中（本機 Port \(SharedConfig.udpPort)）"
                    : (ipcListener.listenerErrorMessage ?? "啟動中")
            )
            diagnosticRow(
                title: "影片語音串流通道",
                value: speechManager.isAudioUDPListening
                    ? (speechManager.isReceivingMediaAudioPackets
                        ? "接收影片聲音中（本機 Port \(SharedConfig.audioUDPPort)）"
                        : "等待影片聲音（本機 Port \(SharedConfig.audioUDPPort)）")
                    : "待機中"
            )
            diagnosticRow(
                title: "已收到畫面資料次數",
                value: "\(ipcListener.receivedPacketCount) 次"
            )
            if ipcListener.extensionMemoryMB > 0 {
                diagnosticRow(
                    title: "錄影模組記憶體用量",
                    value: String(format: "%.1f MB", ipcListener.extensionMemoryMB)
                )
            }
            diagnosticRow(title: "主程式識別碼", value: Bundle.main.bundleIdentifier ?? "未知")
            diagnosticRow(title: "錄影模組識別碼", value: SharedConfig.resolveBroadcastExtensionBundleID())
        } header: {
            Text("進階狀態（除錯用）")
        } footer: {
            Text("螢幕文字與影片語音（靜音可辨識）皆透過本機內部傳輸，真實收音則使用手機麥克風，三者完全獨立運作。")
        }
    }

    // MARK: - Helpers

    private func aspectDescription(_ ratio: Double) -> String {
        if let preset = PiPAspectPreset.nearest(to: ratio) {
            return "\(preset.displayName) (\(String(format: "%.1f:1", ratio)))"
        }
        return String(format: "%.1f : 1", ratio)
    }

    private func customROIBinding(_ keyPath: WritableKeyPath<CGRect, CGFloat>) -> Binding<Double> {
        Binding(
            get: { Double(translationController.ocrSettings.customROI[keyPath: keyPath]) },
            set: { newVal in
                var updated = translationController.ocrSettings
                updated.customROI[keyPath: keyPath] = CGFloat(newVal)
                translationController.ocrSettings = updated
            }
        )
    }

    private func roiSlider(title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.subheadline)
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: 0.02)
        }
    }

    private func roiPreviewDiagram(rect: CGRect) -> some View {
        HStack {
            Spacer()
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.thinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.32), lineWidth: 1.5)
                        )

                    let boxW = geo.size.width * rect.width
                    let boxH = geo.size.height * rect.height
                    let boxX = geo.size.width * rect.minX
                    let boxY = geo.size.height * (1.0 - rect.maxY)

                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.opacity(0.30))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                        )
                        .frame(width: boxW, height: boxH)
                        .offset(x: boxX, y: boxY)
                }
            }
            .frame(width: 92, height: 172)
            Spacer()
        }
        .padding(.vertical, 4)
    }

    private func diagnosticRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospaced())
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}
