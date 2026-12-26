# PiP Screen Translator（離線子母畫面螢幕翻譯器）

專為 **iOS 18+** 打造的純離線即時螢幕翻譯 App。透過 **ReplayKit Broadcast Upload Extension + Vision 本機 OCR + Apple 原生離線 Translation 框架 + Picture-in-Picture (PiP)** 雙 Target 協同運作，在玩外文遊戲、看無字幕影片或閱讀外語 App 時，無需聯網即可於懸浮子母畫面即時顯示譯文。

## 系統架構

| 模組 | 檔案路徑 | 核心技術與職責 |
|---|---|---|
| **Broadcast Upload Extension** | `BroadcastUploadExtension/SampleHandler.swift` | 接收系統螢幕畫面、節流抽幀（預設 0.8s）、`autoreleasepool` 嚴格控管記憶體低於 50 MB 上限、自動偵測橫直畫面方向 (`RPVideoSampleOrientationKey`)、本機 Vision OCR（CJK 語言自動切換 `.accurate`）、防閃爍字串相似度過濾。 |
| **跨行程通訊 (IPC)** | `Shared/SharedConfig.swift`<br>`PiPScreenTranslator/Services/IPCListener.swift` | 透過 App Group `UserDefaults` 傳輸純文字並以 Darwin Notification 即時喚醒主 App。內建 `embedded.mobileprovision` 與 `PlugIns` 動態偵測，側載重簽改變 Bundle ID / App Group 也能自動對齊。 |
| **PiP 字幕渲染引擎** | `PiPScreenTranslator/Services/PiPManager.swift` | `AVAudioSession (.playback, .mixWithOthers)` 不打斷遊戲或音樂聲音；將譯文動態排版為 `CMSampleBuffer` 推播至 `AVSampleBufferDisplayLayer` 與 `AVPictureInPictureController`，並藉由 PiP 自動維持主 App 背景存活。 |
| **離線翻譯排程** | `PiPScreenTranslator/Services/TranslationController.swift` | 綁定 SwiftUI `.translationTask`，搭配 `AsyncStream(.bufferingNewest(1))` 持續在背景消費最新 OCR 結果、避免堆積過時字幕；支援 `LanguageAvailability` 檢查與一鍵提前下載離線語言包。 |

## 主要功能

- **100% 離線翻譯**：使用 Apple iOS 18 原生 `Translation` 框架，下載系統離線語言包後完全免網路、免 API Key。
- **支援多語系與自動偵測**：支援英文、日文、韓文、繁簡中文、法德西義葡俄泰越文，並自動同步對應的 Vision OCR 辨識語系。
- **防閃爍與可調 ROI 區域**：內建全螢幕、下方字幕區、中央對話框、上方區域與自訂視覺化 ROI 範圍，搭配相似度門檻（預設 90%）避免標點抖動造成字幕閃爍。
- **彈性 PiP 外觀**：提供 3 種比例（寬幅 4:1 / 標準 3:1 / 多行對話卡 2:1）、3 種配色主題、自動縮放防裁切字體、以及原文＋譯文雙語顯示切換。
- **內建測試與側載診斷**：無需錄影即可點擊「測試翻譯」驗證離線語言包與 PiP 畫面；設定頁內建 App Group 與 Extension 狀態診斷。

## 取得 IPA（GitHub Actions 自動打包）

每次推送至 `main` 或手動觸發 **Actions → Build iOS IPA**，GitHub Actions 都會在 `macos-15` 環境使用 XcodeGen 自動編譯並打包兩種 `.ipa`：

1. **`PiPScreenTranslator-sideload.ipa`（推薦）**：已透過 ad-hoc 簽章將 `com.apple.security.application-groups` 寫入主 App 與 Extension 的 Mach-O Entitlements，適合 **AltStore / SideStore / Sideloadly / LiveContainer / TrollStore** 直接重簽安裝。
2. **`PiPScreenTranslator-unsigned.ipa`**：原始未簽章版本，適合自訂重簽工具流程。

> **提示**：你也可以在 GitHub Actions 頁面點擊 **Run workflow**，輸入自己的 `bundle_id`（例如 `com.yourname.piptranslate`）即時產出專屬 Bundle ID 的 IPA。

## 使用 Xcode 本機編譯（推薦有 Mac 者）

```bash
# 1. 安裝 XcodeGen（若尚未安裝）
brew install xcodegen

# 2. 產生 Xcode 專案（可先編輯 project.yml 中的 APP_BUNDLE_IDENTIFIER）
xcodegen generate

# 3. 開啟專案並在兩個 Target（PiPScreenTranslator 與 BroadcastUploadExtension）選擇你的 Signing Team
open PiPScreenTranslator.xcodeproj
```

## 使用步驟

1. **下載離線語言包**：開啟 App，選擇來源語言與目標語言（例如 `英文 → 繁體中文` 或 `日文 → 繁體中文`），若顯示「需要下載離線語言包」請點擊「下載語言包」（僅首次需連線）。
2. **啟動子母畫面 (PiP)**：點擊「1. 啟動子母畫面 (PiP)」，懸浮字幕窗會出現。
3. **開始螢幕翻譯**：點擊「2. 開始螢幕畫面翻譯」並在系統彈窗選擇 **PiP 螢幕翻譯 → 開始直播**，接著切換到你的遊戲或影片 App 即可開始即時離線翻譯。

## 側載注意事項

- 免費 Apple ID 側載時，此 App 包含主 App 與 Broadcast Upload Extension，會佔用 **2 個 App ID** 名額。
- 安裝時**請勿移除 App Extensions**，並確保簽章工具保留 App Groups 權限；安裝後可在 App 右上角「設定 → 跨行程 IPC 與側載診斷」確認顯示 `App Group 存取狀態：可正常讀寫`。
- 系統需求：**iOS 18.0 或以上版本**（`Translation` 框架需求）。
