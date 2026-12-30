# PiP Screen Translator（離線子母畫面雙模式翻譯器）

專為 **iOS 18 – iOS 27** 打造的純離線即時翻譯 App，完整採用 **iOS 26 / iOS 27 原生 Liquid Glass 互動玻璃 + 毛玻璃圓角介面**，並將**「螢幕辨識模式」與「語音辨識模式」完全獨立分開**，完全免 App Group 權限，可直接以 **Sideloadly / AltStore / SideStore / LiveContainer** 側載使用。

## 雙獨立翻譯模式

| 模式 | 核心引擎 | 適用場景 |
|---|---|---|
| **螢幕辨識模式** | ReplayKit Broadcast Upload Extension + Vision OCR + Localhost UDP (`127.0.0.1:54321`) | 外文遊戲對話框、無字幕影片、外語 App／網頁；主 App 位於前景自動暫停 OCR 防止遞迴，自動排除頂部狀態列並過濾 PiP 回音。 |
| **語音辨識模式** | `AVAudioEngine` + Apple `Speech` 框架（優先 `requiresOnDeviceRecognition = true` 本機離線模型）+ 每 45 秒自動無縫續接 | 面對面外語對話、聽 Podcast／演講／電腦電視影片即時懸浮字幕翻譯；內建即時聲波視覺化與停頓斷句靈敏度調整。 |

> 切換模式時會自動隔離彼此輸入來源：進入「語音辨識」時自動靜音螢幕 OCR；切回「螢幕辨識」時自動關閉麥克風並切回低耗電 PiP 音訊工作階段。

## 介面設計（iOS 26 / iOS 27 原生 Liquid Glass）

- **原生互動 Liquid Glass**：以 Xcode 26+ SDK 編譯，所有可互動元件（模式切換膠囊、語言選擇器、交換鈕、PiP／錄影／麥克風啟動按鈕、ROI 區域膠囊、斷句靈敏度、測試翻譯、歷史紀錄卡片與導覽列）均套用 `GlassEffectContainer` + `.glassEffect(.regular.interactive(), in: ...)`，在 **iOS 27** 會自動響應系統「設定 → 外觀 → Liquid Glass」透明度滑桿。
- **毛玻璃大圓角層次**：內容卡片採用 `.ultraThinMaterial` 毛玻璃搭配 28pt 連續圓角與光暈漸層背景，並在 iOS 18–25 自動降級為高質感毛玻璃效果。

## 取得 IPA（GitHub Actions 自動打包）

每次推送至 `main` 或手動觸發 **Actions → Build iOS IPA**，GitHub Actions 都會在 `macos-26-intel`（Xcode 26 SDK）自動編譯並產出零 Entitlements 的 `PiPScreenTranslator.ipa`，直接拖進 **Sideloadly / AltStore / SideStore** 即可安裝。

## 使用步驟

1. **下載離線語言包（僅首次）**：選好來源與目標語言後點「**下載語言包**」（下載完成後 100% 離線翻譯）。
2. **啟動子母畫面 (PiP)**：先點「**1. 啟動子母畫面 (PiP)**」讓 App 在背景保持存活。
3. **選擇模式開始翻譯**：
   - **螢幕辨識模式**：點「**2. 開始螢幕畫面翻譯 → 開始直播**」，切至遊戲或影片即可即時翻譯（建議把 PiP 拖到辨識區域外）。
   - **語音辨識模式**：切換至上方「**語音辨識**」分頁，點「**2. 開始語音收音翻譯**」並允許麥克風與語音辨識權限即可即時翻出字幕。
