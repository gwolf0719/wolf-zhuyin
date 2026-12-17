# 狼注音

macOS 專用注音輸入法（大千鍵盤）：自動中英切換、整句選字、Tab 預測（預測尚未開始）。

## 系統環境
- Swift 6.3（Swift Package）：引擎 `WolfEngine`、命令列 `wolf`、輸入法外殼 `WolfIME`、端對端測試 `WolfE2E`。
- **原則：整個專案不依賴 Xcode.app，只用 Command Line Tools**（2026-11-10 使用者定案）。不加 .xcodeproj、xib、storyboard、asset catalog；介面用程式碼寫。
  - `swift test` 直接跑會找不到 `Testing` 模組，一律用 `make test`（Makefile 已帶好框架路徑）。
  - 輸入法 `.app` 由 `scripts/build-app.sh` 手動組 bundle + ad-hoc 簽章，`make install` 裝進 `~/Library/Input Methods/` 並登記。
  - 改了輸入法程式後重裝，腳本會結束舊的 `WolfZhuyin` 行程，系統下次切到狼注音時才會載入新版。
- 中文詞庫：`Data/mcbopomofo/data.txt`（小麥注音，MIT，見同目錄 NOTICE.md）＋同目錄 `extra-characters.txt`（詞庫沒收的罕用字，`scripts/gen-extra-characters.swift` 產生，不手改）。
- 英文詞表：系統的 `/usr/share/dict/words` + `EnglishWords.swift` 內的常用字清單，沒有詞頻，是暫時方案。

## 驗證
- 打字行為（按鍵 → 組字區 → 送出）寫在引擎的 `Composer`，外殼只做事件轉接；新增行為時在 `ComposerTests` 補測試，不要把邏輯寫進 `WolfIME`。
- `make test`：單元測試、不變式測試、評測集正確率門檻。
- `make install`：先跑 `make test`，通過才建置並安裝輸入法；`WolfZhuyin --status` 可查系統是否認得、是否啟用。實際打字要人在系統設定啟用後手動試。
- `make e2e`：在真實文字視窗切到已安裝的狼注音、送鍵盤事件、比對文字框內容（`make install` 會自動跑）。
  - 送鍵一定要用 `CGEvent` 包成的 `NSEvent`；手工拼的 `NSEvent.keyEvent` 不會被系統轉給輸入法，任何輸入法都測不過。
  - 終端機會印 `error messaging the mach port for IMKCFRunLoopWakeUpReliable`，是雜訊，不代表失敗。
  - 系統給輸入模式的識別碼是 `tw.foso.inputmethod.WolfZhuyin.WolfZhuyin.Zhuyin`（中間多一段 bundle 名稱），不是 Info.plist 裡寫的 key。
- 除錯紀錄：`touch ~/Library/Logs/WolfZhuyin.debug` 後，伺服器會寫 `~/Library/Logs/WolfZhuyin.log`（啟動、連線到哪個 app、每次按鍵有沒有被處理；不含按鍵內容）。開關隨時生效，不必重啟輸入法；刪掉該檔即關閉。
- 圖示：母圖 `App/Icon/menu-icon-master.png` 原由 Codex `image_gen` 產生（深綠＋奶油），2026-11-18 依「專案只用黑灰白」改成純灰階：用程式把明度對應到 #111111～#FFFFFF，形狀逐點不變（所以不重新生圖）；`make icon` 去掉白角並縮成選單列用的 tiff。
- `make eval`：印出評測集每一句的錯誤與正確率。
- `wolf ptype <按鍵>...`：套上本機學習紀錄（打錯習慣、用詞），印出組字區、送出結果（用紀錄複本走 `Composer`，和輸入法送出的一樣）與 ↓ 前三個候選。**改轉換行為後一定要用它看使用者實際的結果**：`wolf type` 不帶習慣，結果可能不同（2026-11-27 只看 `wolf type` 就說修好，使用者那邊仍顯示「譬ㄢ」）。
- `wolf personal [-v]`：打錯還原的三個數字意義不同——「加上習慣」是拿掉該筆本身看能不能類推；「實際使用」是含該筆本身、單獨打那個字；「放進常用詞裡」最接近實際感受。**評估打錯修正要看後兩個**（2026-12-01 只看第一個，誤判成「按錯一鍵幾乎全沒修」）。用 `WOLF_DATA=<紀錄複本>` 固定資料再比較前後，本機紀錄會隨打字變動。
- `wolf personal` 的「套上全部個人紀錄後，原本對的被改錯」：選字紀錄、用詞紀錄有沒有把常用詞改壞（2026-12-17 才加；之前只驗打錯紀錄，353 筆被改壞一直沒看到）。**改學習規則一定要看這個數字和「常用詞組」一起**。`WOLF_PERSONAL=1 wolf eval|stability <檔案>` 是套上個人紀錄跑句子。
- `WolfIME --panel <輸出.png>`（建置目錄裡的執行檔）：把游標在組字區中間時的選字窗畫成圖檔，不需要螢幕錄製權限。
- `wolf typos [天數]`：列出最近幾天（預設 2）更正過的打錯、次數，以及現在套上本機紀錄會不會修好。時間紀錄在 `typos.json` 旁邊的 `typos-log.tsv`（2026-12-01 起才有，之前的更正沒有時間）。
- `Eval/dev.txt` 可以看錯誤來調參；`Eval/test.txt` 是保留集，只回報數字，不針對它調。

## 派工
- 可規格化的外殼 UI 與獨立審查都派 Codex；引擎演算法自己做。流程、指令、驗收：`docs/dispatch_protocol.md`；實作者經驗：`docs/agent_lessons.md`；實作者入口：`AGENTS.md`。

## 部署
- 公開專案：https://github.com/gwolf0719/wolf-zhuyin （MIT）。
- **發版＝對外發布，要使用者同意才做**：`scripts/release.sh <版本號>`（測試 → 寫版本號 → 打包 → 簽章 → push ＋ GitHub Release）。已安裝的輸入法每天查一次，會自動裝上新版。
- 簽章私鑰在 `~/.config/wolf-zhuyin/release-signing-key`（不在版本庫）。對應公鑰寫死在 `Sources/WolfUpdate/Update.swift`。**私鑰遺失或外洩都要換金鑰，而已安裝的舊版只認舊公鑰，使用者得重新跑安裝指令。**
- 沒有 Apple Developer ID：成品只有 ad-hoc 簽章。靠 `install.sh`（curl 下載不會被 Gatekeeper 隔離）安裝；不要改成讓人從瀏覽器下載 `.app`／`.pkg`，會被擋。
- 只建置 arm64（Command Line Tools 建不了 universal）。
- 確認發版狀態：`gh release list -R gwolf0719/wolf-zhuyin`；已安裝版本：`WolfZhuyin --version`；手動觸發更新：`WolfZhuyin --check-update`。
