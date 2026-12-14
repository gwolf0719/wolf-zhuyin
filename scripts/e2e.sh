#!/bin/bash
# 在真實文字視窗裡切到已安裝的狼注音並送按鍵。視窗會短暫搶走焦點，所以使用者正在操作時會自動略過。
set -uo pipefail
cd "$(dirname "$0")/.."

# 測試打的字不可以記進使用者的學習紀錄（2026-11-10 發現「你好」被測試記了 66 次）。
# 期望的結果也是照固定設定寫的（不自動加空白、不出預測），使用者自己開了這些就會對不上（2026-12-12）。
# 測試期間固定這幾個設定，結束時不管成功失敗都恢復原本的值。輸入法在切換進來時會重讀設定。
DOMAIN=tw.foso.inputmethod.WolfZhuyin
KEYS=(Learning AutoSpace Predictions ModelPredictions)
previous=()
for key in "${KEYS[@]}"; do previous+=("$(defaults read "$DOMAIN" "$key" 2>/dev/null || echo unset)"); done
restore_settings() {
    for i in "${!KEYS[@]}"; do
        if [[ "${previous[$i]}" == unset ]]; then
            defaults delete "$DOMAIN" "${KEYS[$i]}" 2>/dev/null || true
        else
            defaults write "$DOMAIN" "${KEYS[$i]}" -bool "$([[ "${previous[$i]}" == 1 ]] && echo true || echo false)"
        fi
    done
}
trap restore_settings EXIT
for key in "${KEYS[@]}"; do defaults write "$DOMAIN" "$key" -bool false; done

failed=0
skipped=0
run() {
    .build/debug/WolfE2E "$1" "$2" 2>/dev/null
    case $? in
        0) ;;
        75) skipped=$((skipped + 1)) ;;
        *) failed=$((failed + 1)) ;;
    esac
}

run 'su3cl3{enter}' '你好'
run 'ji3m/4Mac283y4,hello world!' '我用Mac打字，hello world！'
run 'su3cl3?ji3' '你好？我'
# 送出後按退格：整段拉回組字區重改（第一下拉回，第二下才刪字）。
run 'su3cl3{enter}{delete}{delete}{enter}' '你'
run 'ji3y94ru8 {enter}{delete}{left}{down}2{enter}' '我再家'
# ↑ 直接跳到沒把握的字並開選字窗。
# 「在家」是詞，裡面的「在」不算沒把握，所以用後面接別的字的句子（和 ComposerTests 同一句）。
run 'ji3y94vu3cj0 {up}2{enter}' '我再喜歡'
# 選取文字後按 \：列出成對的標點，選一個把文字包起來；Esc 取消時原文不變。
run 'su3cl3{enter}{selectall}\1' '「你好」'
run 'su3cl3{enter}{selectall}\{esc}' '你好'
run 'su3cl3{enter}{enter}ji3{enter}{selectall}\1' $'「你好\n我」'
# 純英文：文字寫進去，Enter 交給 app（文字框裡就是換行；表單則是送出）。
run 'hello, world{enter}' $'hello, world\n'
run 'su3cl' '你ㄏㄠ'
run 'y94{down}1' '在'
run 'y94{down}1{down}1' '在'
run 'su3cl3\4' '你好？'
run 'ji3y94ru8 {left}{down}1{enter}' '我在家'
# 游標移回前面：正對著的字被選起來（app 會反白），回到結尾就不選。
WOLF_E2E_SELECTION='在' run 'ji3y94ru8 {left}' '我在家'
WOLF_E2E_SELECTION='' run 'ji3y94ru8 {left}{right}' '我在家'
run 'ji3su{enter}' '我你'
run 'su3cl3q3w{delete}{enter}' '你好'
run 's3ucl3{enter}' '你好'
run 'ji3m/4npm{enter}' '我用npm'
run 'yj/3ej/4100m06{enter}' '總共100元'
run 'C:\\Users{enter}' 'C:\Users'
run 'su3{down}8{enter}' 'su3'
run 'su3{down}9{enter}' 'ㄋㄧˇ'
# 聲調按在結尾韻母前面：直接換成更正的詞；↓ 第二個選回照打的。
run 'u/3qu40{enter}' '影片'
run 'qu40{down}2{enter}' '譬0'
run 'u/3qu40ji3{enter}' '影片我'
# 聲調按在逗號鍵（ㄝ）前面：成詞才換；沒打聲調就送出的換成最常見的字；一聲的空白按在韻母前面。
run 'yj/3ru6,{enter}' '總結'
run 'cl3,g4.{enter}' '好，是。'
run 'ru,{enter}' '接'
run 'tj /{enter}' '充'

if [[ $failed -gt 0 ]]; then
    echo "端對端測試：$failed 句失敗"
    exit 1
fi
if [[ $skipped -gt 0 ]]; then
    echo "端對端測試：$skipped 句因為使用者正在操作而沒有測，稍後再執行 make e2e"
    exit 0
fi
echo "端對端測試：全部通過"
