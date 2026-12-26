# PiP Screen Translator（離線子母畫面螢幕翻譯器）

專為 **iOS 18+** 打造的純離線即時螢幕翻譯 App。透過 **ReplayKit Broadcast Upload Extension + Vision 本機 OCR + Localhost UDP (`127.0.0.1:54321`) + Apple 原生離線 Translation 框架 + Picture-in-Picture (PiP)** 雙 Target 協同運作，完全**不需要 App Group 權限**，使用免費 Apple ID 搭配 **Sideloadly / AltStore / SideStore / LiveContainer** 側載即可開箱即用。

## 系統架構

| 模組 | 檔案路徑 | 核心技術與職責 |
|---|---|---|
| **Broadcast Upload Extension** | `BroadcastUploadExtension/SampleHandler.swift` | 接收系統螢幕畫面、節流抽幀（預設 0.8s）、`autoreleasepool` 嚴格控管記憶體低於 50 MB 上限、自動偵測橫直畫面方向 (`RPVideoSampleOrientationKey`)、本機 Vision OCR（CJK 語言自動切換 `.accurate`）、防閃爍字串相似度過濾，完成後透過本機 UDP 送出純文字。 |
| **跨行程通訊 (Localhost UDP)** | `Shared/LocalUDPIPC.swift`<br>`PiPScreenTranslator/Services/IPCListener.swift` | 使用 Apple 原生 `Network` 框架（`NWListener` / `NWConnection`）在裝置內部 `127.0.0.1:54321` 以 UDP 傳送 OCR 文字與廣播狀態，同時自動回傳最新 OCR 設定（語系、ROI、抽幀間隔）。**零特殊 Entitlements、免 App Group、100% 離線低延遲**。 |
| **PiP 字幕渲染引擎** | `PiPScreenTranslator/Services/PiPManager.swift` | `AVAudioSession (.playback, .mixWithOthers)` 不打斷遊戲或音樂聲音；將譯文動態排版為 `CMSampleBuffer` 推播至 `AVSampleBufferDisplayLayer` 與 `AVPictureInPictureController`，並藉由 PiP 自動維持主 App 背景存活以持續監聽本機 UDP。 |
| **離線翻譯排程** | `PiPScreenTranslator/Services/TranslationController.swift` | 綁定 SwiftUI `.translationTask`，搭配 `AsyncStream(.bufferingNewest(1))` 持續在背景消費最新 OCR 結果、避免堆積過時字幕；支援 `LanguageAvailability` 檢查與一鍵提前下載離線語言包。 |

## 主要功能

- **零 App Group 權限需求**：徹底避開 Sideloadly / 免費 Apple ID 側載移除 App Groups 導致無法通訊的問題。
- **100% 離線翻譯**：使用 Apple iOS 18 原生 `Translation` 框架，下載系統離線語言包後完全免網路、免 API Key。
- **支援多語系與自動偵測**：支援英文、日文、韓文、繁簡中文、法德西義葡俄泰越文，並自動同步對應的 Vision OCR 辨識語系。
- **防閃爍與可調 ROI 區域**：內建全螢幕、下方字幕區、中央對話框、上方區域與自訂視覺化 ROI 範圍，搭配相似度門檻（預設 90%）避免標點抖動造成字幕閃爍。
- **彈性 PiP 外觀**：提供 3 種比例（寬幅 4:1 / 標準 3:1 / 多行對話卡 2:1）、3 種配色主題、自動縮放防裁切字體、以及原文＋譯文雙語顯示切換。

## 取得 IPA（GitHub Actions 自動打包）

每次推送至 `main` 或手動觸發 **Actions → Build iOS IPA**，GitHub Actions 都會在 `macos-15` 環境使用 XcodeGen 自動編譯並產出 `PiPScreenTranslator.ipa`（內含主 App 與 `BroadcastUploadExtension.appex`，無任何特殊 Entitlements），可直接丟進 **Sideloadly / AltStore / SideStore / LiveContainer / TrollStore** 安裝。

> **提示**：也可在 GitHub Actions 頁面點擊 **Run workflow**，輸入自訂 `bundle_id` 即時產出專屬 Bundle ID 的 IPA。

## 使用步驟（重要順序）

1. **允許本機網路權限（僅首次）**：首次開啟 App 啟動本機 UDP 監聽器時，若 iOS 跳出「允許尋找並連線到區域網路上的裝置」，請點選「**允許**」（僅用於 `127.0.0.1` 裝置內部傳輸，不會連外）。
2. **下載離線語言包（僅首次）**：選好來源與目標語言（如 `英文 → 繁體中文` 或 `日文 → 繁體中文`），點「**下載語言包**」（也可先點「**測試翻譯**」驗證）。
3. **先啟動子母畫面 (PiP)**：點擊「**1. 啟動子母畫面 (PiP)**」，讓懸浮字幕窗保持主 App 在背景存活、持續監聽 UDP `54321`。
4. **再開始螢幕翻譯**：點擊「**2. 開始螢幕畫面翻譯**」並點「**開始直播**」，切回遊戲或影片 App 即可即時在子母畫面看到離線譯文。

## 使用 Xcode 本機編譯

```bash
brew install xcodegen
xcodegen generate
open PiPScreenTranslator.xcodeproj
```

## 側載注意事項

- 免費 Apple ID 側載時，本 App 包含主 App 與 Broadcast Upload Extension，會佔用 **2 個 App ID** 名額。
- 安裝時**請保留 App Extension（BroadcastUploadExtension）**，切勿移除擴充功能。
- 系統需求：**iOS 18.0 或以上版本**（`Translation` 框架需求）。
