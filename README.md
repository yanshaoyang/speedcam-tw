# 測速照相提醒（iPhone App＋網頁版）

開車用的固定式測速照相提醒。資料來自警政署「測速執法設置點」（政府資料開放平臺 7320），GitHub 每天台灣時間 03:17 自動抓最新資料並更新網頁。

## iPhone App（可背景執行，建議用這個）
用 AltStore 或 SideStore 安裝，來源網址：`https://yanshaoyang.github.io/speedcam-tw/altstore.json`

1. iPhone「設定 → 隱私權與安全性 → 開發者模式」打開（會重開機）。
2. 裝好 AltStore（Windows 電腦用 AltServer）或 SideStore。
3. 在 AltStore／SideStore 的「來源（Sources）」加入上面的網址，安裝「測速提醒」。
4. 第一次按「開始」選「使用 App 期間」允許定位。之後可以鎖螢幕、切到導航或音樂，會繼續提醒（螢幕上方藍色定位標示）。
5. 免費 Apple ID 每 7 天要續簽，可以提早續（第 5、6 天就續），設定會保留。AltStore 在電腦開著 AltServer、同一個 Wi-Fi 時會自動續；SideStore 可以在手機上自己續。
6. 免費 Apple ID 同時最多 3 個自己安裝的 App（AltStore、SideStore、測速提醒剛好 3 個）。

App 改版：推到 `ios/` 後，GitHub 的 Mac 雲端主機自動編譯成 `.ipa` 放到 Releases，並更新上面的來源，AltStore／SideStore 會顯示有更新。

聲音：前方測速的提示音和音樂一起播（音樂照放）；超速警告時音樂暫時變小聲，響完恢復（可在設定關掉）。

## 網頁版（不能背景執行）
1. 用 **Safari** 開網頁 → 下方「分享」→「加入主畫面」。
2. 第一次按「開始」會問定位權限，選「使用 App 期間」。
3. 開車前：手機用藍牙連車上音響 → 打開「測速提醒」→ 按「開始」→ 手機架好。

## 怎麼減少誤判
- 只提醒**前方、同方向**的照相機（對向車道、後方、旁邊平行道路的不叫）。
- 依目前時速：沒超速只輕輕叮一聲（可關掉），超速才連續警告；接近 150 公尺還超速會再警告一次。
- 提醒距離依車速調整：時速 × 8 公尺（300～1000 公尺）。
- 還是不準的點：停車後到「設定 → 最近提醒過的點」按「不準」，以後不再提醒。

## 聲音
- 預設「提示音」：和音樂混在一起播放，**音樂不中斷**；藍牙連線時從車上音響出來。
- 「語音」：iPhone 會讓音樂暫時變小聲，講完恢復。
- 沒聲音：檢查 iPhone 側邊靜音鍵、車上音響是否切在藍牙。

## 限制
- 畫面要一直開著、在最前面；鎖螢幕或切到其他 App 就不會提醒（網頁程式的限制）。
- 沒有移動式測速（官方沒有即時資料）、區間測速、闖紅燈照相。
- 高架橋上下重疊的路段無法分辨，可用「不準」排除。

## 交接
完整需求、架構、決定與下一步：[docs/交接.md](docs/交接.md)

## 檔案
- `ios/`：iPhone App（`SpeedCam/Core/SpeedCore.swift` 判斷邏輯，與網頁版同規則；`project.yml` 給 XcodeGen）
- `.github/workflows/ios.yml`：編譯 App、發佈 Release；`scripts/make_altstore_source.py` 產生 AltStore／SideStore 來源
- `web/`：網頁（`core.js` 判斷邏輯、`app.js` 畫面／GPS／聲音）
- `scripts/update_data.py`：抓官方資料轉成 `web/data/cameras.json`
- `.github/workflows/update.yml`：每天更新並發佈到 GitHub Pages
- 測試：`ios/Tests/main.swift`（App 判斷邏輯，在 Mac 上用 swiftc 跑）、`python3 tests/test_update_data.py`、`node tests/core.test.js`、`node tests/e2e.js`（模擬開車）
