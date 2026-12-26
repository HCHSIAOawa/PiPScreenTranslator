import SwiftUI

struct SettingsSheetView: View {
    @EnvironmentObject private var pipManager: PiPManager
    @EnvironmentObject private var ipcListener: IPCListener
    @EnvironmentObject private var translationController: TranslationController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                ocrPerformanceSection
                roiSection
                pipAppearanceSection
                diagnosticsSection
            }
            .navigationTitle("翻譯與辨識設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: - OCR Performance

    private var ocrPerformanceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("抽幀間隔")
                    Spacer()
                    Text(String(format: "%.1f 秒", translationController.ocrSettings.captureInterval))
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

            Picker("辨識精準度", selection: Binding(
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
                    Text("防閃爍相似度門檻")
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
            Text("Vision OCR 辨識引擎")
        } footer: {
            Text("日文／韓文／中文會自動切換至精準模型以確保字元辨識正確。相似度高於門檻的微幅雜訊將自動忽略，避免子母畫面閃爍。")
        }
    }

    // MARK: - Region of Interest

    private var roiSection: some View {
        Section {
            Picker("預設範圍", selection: Binding(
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

            // Visual preview of the normalized Vision ROI rect
            roiPreviewDiagram(rect: translationController.ocrSettings.effectiveRegionOfInterest)

            if translationController.ocrSettings.roiPreset == .custom {
                roiSlider(
                    title: "左邊界 (X)",
                    value: customROIBinding(\.origin.x),
                    range: 0.0...0.80
                )
                roiSlider(
                    title: "下邊界 (Vision Y)",
                    value: customROIBinding(\.origin.y),
                    range: 0.0...0.80
                )
                roiSlider(
                    title: "寬度 (Width)",
                    value: customROIBinding(\.size.width),
                    range: 0.15...1.0
                )
                roiSlider(
                    title: "高度 (Height)",
                    value: customROIBinding(\.size.height),
                    range: 0.10...1.0
                )
            }
        } header: {
            Text("辨識畫面區域 (ROI)")
        } footer: {
            Text("只掃描字幕或對話框區域可減少背景干擾、加快辨識並降低擴充功能記憶體用量。")
        }
    }

    // MARK: - PiP Appearance

    private var pipAppearanceSection: some View {
        Section("子母畫面 (PiP) 外觀") {
            Picker("視窗比例", selection: $pipManager.style.aspectPreset) {
                ForEach(PiPAspectPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            Picker("字幕配色", selection: $pipManager.style.theme) {
                ForEach(PiPColorTheme.allCases) { theme in
                    Text(theme.displayName).tag(theme)
                }
            }

            Toggle("雙語顯示（同時顯示原文與譯文）", isOn: $pipManager.style.showBilingual)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("最大字體大小")
                    Spacer()
                    Text("\(Int(pipManager.style.maxFontSize)) pt")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $pipManager.style.maxFontSize, in: 20...48, step: 2)
            }
        }
    }

    // MARK: - Localhost UDP Diagnostics

    private var diagnosticsSection: some View {
        Section {
            diagnosticRow(
                title: "本機 UDP 通道",
                value: "\(SharedConfig.udpHost):\(SharedConfig.udpPort)"
            )
            diagnosticRow(
                title: "UDP 監聽狀態",
                value: ipcListener.isUDPListening
                    ? "監聽中（免 App Group 權限）"
                    : (ipcListener.listenerErrorMessage ?? "啟動中")
            )
            diagnosticRow(
                title: "累計接收封包數",
                value: "\(ipcListener.receivedPacketCount) 筆"
            )
            diagnosticRow(title: "主 App Bundle ID", value: Bundle.main.bundleIdentifier ?? "未知")
            diagnosticRow(title: "Extension Bundle ID", value: SharedConfig.resolveBroadcastExtensionBundleID())
        } header: {
            Text("跨行程 UDP 通訊診斷")
        } footer: {
            Text("使用 Apple 原生 Network 框架透過裝置內部迴路 127.0.0.1:54321 UDP 傳輸，完全不依賴 App Group 權限。使用時請先啟動 PiP 子母畫面以維持背景存活，再開始螢幕錄影。")
        }
    }

    // MARK: - Helpers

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
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.systemGray5))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.secondary.opacity(0.4), lineWidth: 1.5)
                        )

                    // Convert Vision bottom-left origin to SwiftUI top-left origin
                    let boxW = geo.size.width * rect.width
                    let boxH = geo.size.height * rect.height
                    let boxX = geo.size.width * rect.minX
                    let boxY = geo.size.height * (1.0 - rect.maxY)

                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(0.28))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color.accentColor, lineWidth: 2)
                        )
                        .frame(width: boxW, height: boxH)
                        .offset(x: boxX, y: boxY)
                }
            }
            .frame(width: 96, height: 180)
            Spacer()
        }
        .padding(.vertical, 6)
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
