import Carbon
import Cocoa
import InputMethodKit
import WolfEngine

/// 最小外殼：只負責把按鍵事件翻成 `Composer.Key`，再照結果更新組字區。行為邏輯都在 `Composer`。
@objc(WolfInputController)
final class WolfInputController: IMKInputController {
    private var composer = Preferences(defaults: .standard).composer(lexicon: sharedLexicon, stores: sharedStores)
    private static let noReplacement = NSRange(location: NSNotFound, length: NSNotFound)
    /// 送出後的預測提示放多久；停太久沒動作就收掉，之後的 Tab 照常交給 app。
    private static let predictionLifetime: TimeInterval = 8
    private var predictionExpiry: DispatchWorkItem?
    private var composerIsIdle = true
    private var englishCommit: DispatchWorkItem?
    private var englishPassThrough = true
    /// 純英文停頓這麼久，就先寫進輸入框。
    private static let englishPause: TimeInterval = 0.8
    /// 用本機模型補充預測（設定裡的開關，而且模型可用）。
    private var usesModelPredictions = false
    /// 最近送出的文字，給模型當前文。換視窗、點滑鼠就清掉，因為游標可能已經不在原處。
    private var recentCommitted = ""
    private var modelRequest: DispatchWorkItem?
    /// 正在算的模型預測；前文一變就取消，不讓過期的工作佔著模型。
    private var modelTask: Task<Void, Never>?
    private var lastCursorRect = NSRect.zero
    /// 停止打字這麼久才問模型，避免每打一鍵就問一次。
    private static let modelDelay: TimeInterval = 0.25

    override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        super.init(server: server, delegate: delegate, client: inputClient)
        NotificationCenter.default.addObserver(
            self, selector: #selector(preferencesDidChange(_:)), name: Preferences.didChangeNotification, object: nil
        )
        debugLog("controller init")
    }

    deinit {
        NotificationCenter.default.removeObserver(self, name: Preferences.didChangeNotification, object: nil)
    }

    override func activateServer(_ sender: Any!) {
        debugLog("activateServer app=\((sender as? IMKTextInput)?.bundleIdentifier() ?? "?")")
        super.activateServer(sender)
        reloadPreferences()
    }

    @objc private func preferencesDidChange(_ notification: Notification) {
        reloadPreferences()
    }

    private func reloadPreferences() {
        // 先把舊引擎的組字送回原輸入處，避免切換選項時丟掉尚未送出的字。
        guard let client = client() else { return }
        commitComposition(client)
        let preferences = Preferences(defaults: .standard)
        composer = preferences.composer(lexicon: sharedLexicon, stores: sharedStores)
        englishPassThrough = preferences.englishPassThrough
        usesModelPredictions = preferences.predictions && preferences.modelPredictions && ModelPredictor.isAvailable
    }

    /// 停頓一下之後，把目前的句子交給本機模型續寫；結果回來時前文沒變才採用。
    private func requestModelPrediction() {
        modelRequest?.cancel()
        modelRequest = nil
        modelTask?.cancel()
        modelTask = nil
        guard usesModelPredictions, let context = composer.predictionContext, !context.isEmpty else { return }
        // 組字中：前文是「最近送出的＋組字區」；剛送出：最近送出的結尾就是它。
        let text = recentCommitted.hasSuffix(context) ? recentCommitted : recentCommitted + context
        let request = DispatchWorkItem { [weak self] in
            let lexicon = sharedLexicon
            self?.modelTask = ModelPredictor.predict(after: text, isKnown: { lexicon.contains($0) }) { predictions in
                guard let self, let result = self.composer.offer(predictions: predictions, for: context),
                      result.candidates.isEmpty, !result.predictions.isEmpty else { return }
                CandidatePanel.shared.show(predictions: result.predictions, near: self.lastCursorRect)
                if result.marked.isEmpty { self.schedulePredictionExpiry() }
            }
        }
        modelRequest = request
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.modelDelay, execute: request)
    }

    override func menu() -> NSMenu! {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "狼注音設定…", action: #selector(openSettings(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "學習紀錄…", action: #selector(openLearned(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "檢查更新", action: #selector(checkForUpdates(_:)), keyEquivalent: ""))
        return menu
    }

    @objc private func openSettings(_ sender: Any?) {
        SettingsWindow.shared.show()
    }

    @objc private func openLearned(_ sender: Any?) {
        // 先把還在組字的內容送出，紀錄才是最新的。
        if let client = client() { commitComposition(client) }
        if LearnedWindow.shared == nil { LearnedWindow.shared = LearnedWindow(stores: sharedStores) }
        LearnedWindow.shared?.show()
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        SettingsWindow.shared.show(checkForUpdates: true)
    }

    /// 除了按鍵，也收滑鼠點擊：點了別的地方，送出後的預測就不算數。
    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask([.keyDown, .leftMouseDown, .rightMouseDown]).rawValue)
    }

    /// 送出後的預測提示放一陣子就收掉，之後的 Tab 照常交給 app。
    private func schedulePredictionExpiry() {
        predictionExpiry?.cancel()
        let expiry = DispatchWorkItem { [weak self] in self?.dismissPrediction() }
        predictionExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.predictionLifetime, execute: expiry)
    }

    /// 組字區只有英文、數字且停下來：先寫進輸入框（網頁的自動推薦要看到文字才會出現）。
    private func scheduleEnglishCommit() {
        englishCommit?.cancel()
        englishCommit = nil
        guard englishPassThrough, !composerIsIdle else { return }
        let work = DispatchWorkItem { [weak self] in self?.commitEnglishNow() }
        englishCommit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.englishPause, execute: work)
    }

    private func commitEnglishNow() {
        englishCommit = nil
        guard let client = client() as? IMKTextInput, let text = composer.commitPlainEnglish()?.commit else { return }
        debugLog("停頓後先寫入純英文")
        client.insertText(text, replacementRange: Self.noReplacement)
        recentCommitted = String((recentCommitted + text).suffix(ModelPredictor.contextLength))
        composerIsIdle = true
        CandidatePanel.shared.hide()
    }

    private func dismissPrediction() {
        modelRequest?.cancel()
        modelRequest = nil
        predictionExpiry?.cancel()
        predictionExpiry = nil
        composer.dismissPrediction()
        CandidatePanel.shared.hide()
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        if let event, event.type == .leftMouseDown || event.type == .rightMouseDown {
            // 只在沒有組字時收掉預測；組字中的點擊照系統原本的方式處理。
            // 游標可能被點到別處了，之前送出的文字不再是前文。
            recentCommitted = ""
            composer.forgetCommit()
            if composerIsIdle { dismissPrediction() }
            return false
        }
        guard let event, event.type == .keyDown, let client = sender as? IMKTextInput else {
            debugLog("handle：不是 keyDown 或 client 不支援文字輸入 type=\(event?.type.rawValue ?? 0) client=\(type(of: sender as Any))")
            return false
        }

        let key = Self.key(for: event)
        if key == .backspace, reopenCommitted(in: client) { return true }
        let result = wrapSelection(for: key, in: client) ?? composer.handle(key)
        // 只記有沒有處理，不記按了什麼鍵。
        debugLog("handle keyDown app=\(client.bundleIdentifier() ?? "?") handled=\(result.handled) commit=\(result.commit != nil) marked=\(!result.marked.isEmpty)")
        if let text = result.commit {
            client.insertText(text, replacementRange: Self.noReplacement)
            recentCommitted = String((recentCommitted + text).suffix(ModelPredictor.contextLength))
        }
        // 游標位置換算成 UTF-16 長度（系統文字 API 的單位）。
        let cursorLocation = String(result.marked.prefix(result.cursor)).utf16.count
        if result.handled {
            client.setMarkedText(
                Self.markedText(for: result),
                selectionRange: Self.selectionRange(for: result),
                replacementRange: Self.noReplacement
            )
        }
        predictionExpiry?.cancel()
        predictionExpiry = nil
        composerIsIdle = result.marked.isEmpty
        // 游標移回組字區中間時，在選字窗標出現在對著哪個字（不靠 app 自己畫組字區的樣式）。
        let focus = result.cursor < result.marked.count && !result.focus.isEmpty && !result.cyclesWithTab
            ? CandidatePanel.focusLine(marked: result.marked, focus: result.focus) : nil
        if result.candidates.isEmpty, !result.predictions.isEmpty {
            CandidatePanel.shared.show(predictions: result.predictions, near: Self.cursorRect(in: client, at: cursorLocation))
            if result.marked.isEmpty { schedulePredictionExpiry() }
        } else if result.candidates.isEmpty {
            if let focus { CandidatePanel.shared.show(focus: focus, near: Self.cursorRect(in: client, at: cursorLocation)) }
            else { CandidatePanel.shared.hide() }
        } else {
            CandidatePanel.shared.show(
                candidates: result.candidates, highlighted: result.highlighted, cyclesWithTab: result.cyclesWithTab,
                focus: focus, near: Self.cursorRect(in: client, at: cursorLocation)
            )
        }
        lastCursorRect = Self.cursorRect(in: client, at: cursorLocation)
        requestModelPrediction()
        scheduleEnglishCommit()
        return result.handled
    }

    /// 選了一段文字後按符號鍵：列出成對的標點來包住它。讀不到選取內容的 app（終端機等）照常開符號表。
    private func wrapSelection(for key: Composer.Key, in client: IMKTextInput) -> Composer.Result? {
        guard key == .character(Composer.symbolKey), composerIsIdle else { return nil }
        let selection = client.selectedRange()
        guard selection.location != NSNotFound, selection.length > 0, selection.length <= Composer.wrapLimit * 2,
              let selected = client.attributedSubstring(from: selection)?.string, selected.utf16.count == selection.length
        else { return nil }
        return composer.wrap(selected)
    }

    /// 剛送出就按退格：把那一段拉回組字區重改。只有確認得了「游標前面真的還是剛送出的文字」的 app 才做；
    /// 確認不了（終端機等不回報內容的 app）時，退格照常刪一個字。
    private func reopenCommitted(in client: IMKTextInput) -> Bool {
        guard let text = composer.reopenableText else { return false }
        let length = text.utf16.count
        let selection = client.selectedRange()
        guard selection.location != NSNotFound, selection.length == 0, selection.location >= length else { return false }
        let range = NSRange(location: selection.location - length, length: length)
        guard client.attributedSubstring(from: range)?.string == text, let result = composer.reopen() else { return false }
        let cursorLocation = String(result.marked.prefix(result.cursor)).utf16.count
        client.setMarkedText(
            Self.markedText(for: result),
            selectionRange: Self.selectionRange(for: result),
            replacementRange: range
        )
        // 這裡不能讀 markedRange 來確認 app 有沒有照做：按鍵還沒處理完之前，系統回報的仍是舊狀態，
        // 永遠對不上。2026-11-12 起靠它判斷，結果每次都當成失敗、把剛拉回的整段清空——
        // WebKit 與原生文字框整段消失（使用者 2026-12-12 回報），Chrome 類則只是拉不回來。
        // 實測 NSTextView、WebKit、Chrome 都照 replacementRange 取代。
        debugLog("reopen：已拉回組字區")
        recentCommitted = String(recentCommitted.dropLast(text.count))
        predictionExpiry?.cancel()
        predictionExpiry = nil
        composerIsIdle = false
        CandidatePanel.shared.hide()
        lastCursorRect = Self.cursorRect(in: client, at: cursorLocation)
        return true
    }

    override func deactivateServer(_ sender: Any!) {
        debugLog("deactivateServer app=\((sender as? IMKTextInput)?.bundleIdentifier() ?? "?")")
        recentCommitted = ""
        englishCommit?.cancel()
        englishCommit = nil
        composer.forgetCommit()
        dismissPrediction()
        super.deactivateServer(sender)
        // 新版已換好、要結束行程換版之前，先等學習紀錄寫完。
        if Updater.pendingRestart { sharedStores.flush() }
        Updater.restartIfPending()
    }

    override func commitComposition(_ sender: Any!) {
        CandidatePanel.shared.hide()
        if let client = sender as? IMKTextInput, let text = composer.flush() {
            client.insertText(text, replacementRange: Self.noReplacement)
        }
    }

    /// 組字區裡要 app 標出來的範圍。游標在結尾（正常打字）時只是一個插入點；
    /// 游標移回前面改字時，把正對著的那個字整個選起來，app 會把它反白：
    /// 粗細底線的差別在多數 app 裡只有一兩個像素，長句裡看不出游標停在哪（使用者 2026-12-11 回報）。
    private static func selectionRange(for result: Composer.Result) -> NSRange {
        let cursor = String(result.marked.prefix(result.cursor)).utf16.count
        guard result.cursor < result.marked.count, !result.focus.isEmpty else { return NSRange(location: cursor, length: 0) }
        let start = String(result.marked.prefix(result.focus.lowerBound)).utf16.count
        return NSRange(location: start, length: cursor - start)
    }

    /// 組字區的樣式：整段細底線，游標正對著的那個字用粗底線，一眼看得出現在改的是哪個字。
    private static func markedText(for result: Composer.Result) -> NSAttributedString {
        let text = NSMutableAttributedString(string: result.marked)
        let whole = NSRange(location: 0, length: text.length)
        text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: whole)
        text.addAttribute(.markedClauseSegment, value: 0, range: whole)
        // 游標在結尾（正常打字）不標：系統會把標成焦點的那一段回報成選取範圍，最後一個字就一直是「被選取」。
        guard result.cursor < result.marked.count, !result.focus.isEmpty else { return text }
        let start = String(result.marked.prefix(result.focus.lowerBound)).utf16.count
        let end = String(result.marked.prefix(result.focus.upperBound)).utf16.count
        let focus = NSRange(location: start, length: end - start)
        text.addAttribute(.underlineStyle, value: NSUnderlineStyle.thick.rawValue, range: focus)
        text.addAttribute(.markedClauseSegment, value: 1, range: focus)
        return text
    }

    /// 游標在螢幕上的位置。組字區結尾那個位置很多 app 不回報，所以改問前一個字，再不行就問開頭。
    private static func cursorRect(in client: IMKTextInput, at location: Int) -> NSRect {
        for index in [max(location - 1, 0), 0] {
            var rect = NSRect.zero
            client.attributes(forCharacterIndex: index, lineHeightRectangle: &rect)
            if rect != .zero { return rect }
        }
        return .zero
    }

    private static func key(for event: NSEvent) -> Composer.Key {
        if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty { return .other }
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: return .enter
        case kVK_Delete: return .backspace
        case kVK_Escape: return .escape
        case kVK_Tab: return event.modifierFlags.contains(.shift) ? .other : .tab
        case kVK_UpArrow: return .up
        case kVK_DownArrow: return .down
        case kVK_LeftArrow: return .left
        case kVK_RightArrow: return .right
        default: break
        }
        if let characters = event.characters, characters.count == 1,
           let scalar = characters.unicodeScalars.first, (0x20...0x7E).contains(scalar.value) {
            return .character(Character(scalar))
        }
        return .other
    }
}

/// 建了 ~/Library/Logs/WolfZhuyin.debug 這個空檔才寫紀錄到 WolfZhuyin.log。紀錄不含按鍵內容。
/// 每次都重新看開關在不在：出問題的當下就能打開，不必重啟輸入法（重啟會把出事的狀態清掉）。
private let debugLogFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
private var debugLogURL: URL? {
    guard FileManager.default.fileExists(atPath: debugLogFolder.appendingPathComponent("WolfZhuyin.debug").path) else { return nil }
    return debugLogFolder.appendingPathComponent("WolfZhuyin.log")
}

func debugLog(_ message: String) {
    guard let url = debugLogURL, let data = "\(Date()) \(message)\n".data(using: .utf8) else { return }
    if let handle = try? FileHandle(forWritingTo: url) {
        let size = handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
        // 開著不關會一直長（2026-12-14 已 35 MB）：超過 5 MB 就換檔，只留上一份。
        if size > 5_000_000 {
            let previous = url.deletingPathExtension().appendingPathExtension("previous.log")
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.moveItem(at: url, to: previous)
        }
    } else {
        try? data.write(to: url)
    }
}
