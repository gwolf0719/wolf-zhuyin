import Carbon
import Cocoa
import InputMethodKit
import WolfEngine

// 打包後的用法：
//   WolfZhuyin --register   向系統登記這個輸入法（安裝後跑一次）
//   WolfZhuyin --enable     把它加入使用者的輸入方式（等同在系統設定手動加入）
//   WolfZhuyin --check-update  立刻檢查並安裝新版
//   WolfZhuyin --settings   開啟設定視窗，關閉後結束程式
//   WolfZhuyin --learned <資料夾>  用指定資料夾裡的紀錄開「學習紀錄」視窗（驗收畫面用；
//                           真正的紀錄只能從輸入法選單開，因為要和常駐的輸入法共用記憶體裡的那一份）
//   WolfZhuyin --panel <png>  把「游標在組字區中間」的選字窗畫成圖檔（驗收畫面用）
//   WolfZhuyin --version    印出版本
//   WolfZhuyin --predict <前文>  用本機模型預測接下來的內容，印出每個結果回來的時間（驗證與調提示詞用）
//   WolfZhuyin --status     印出系統是否認得、是否已啟用
// 不帶參數時由系統啟動，作為輸入法伺服器常駐。

private func installedSource() -> TISInputSource? {
    let filter = [kTISPropertyBundleID as String: Bundle.main.bundleIdentifier ?? ""] as CFDictionary
    let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
    return sources?.first
}

switch CommandLine.arguments.dropFirst().first {
case "--settings":
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    SettingsWindow.shared.terminatesOnClose = true
    SettingsWindow.shared.show()
    app.run()
    exit(0)

case "--learned":
    guard let path = CommandLine.arguments.dropFirst(2).first else {
        print("用法：WolfZhuyin --learned <資料夾>")
        exit(2)
    }
    let folder = URL(fileURLWithPath: path)
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let viewer = LearnedWindow(stores: Preferences.Stores(
        phrases: UserPhrases(fileURL: folder.appendingPathComponent("user-phrases.json")),
        history: UserHistory(fileURL: folder.appendingPathComponent("history.json")),
        typos: UserTypos(fileURL: folder.appendingPathComponent("typos.json"))
    ))
    viewer.terminatesOnClose = true
    LearnedWindow.shared = viewer
    viewer.show(kind: LearnedEntry.Kind(rawValue: Int(CommandLine.arguments.dropFirst(3).first ?? "0") ?? 0) ?? .phrase)
    app.run()
    exit(0)

case "--panel":
    // 把「游標移回組字區中間」時的選字窗畫成圖檔（驗收畫面用，不必螢幕錄製權限）。
    guard let path = CommandLine.arguments.dropFirst(2).first else {
        print("用法：WolfZhuyin --panel <輸出.png>")
        exit(2)
    }
    _ = NSApplication.shared
    let line = CandidatePanel.focusLine(marked: "我今天再家裡寫程式跟開會", focus: 3..<4)
    var images: [NSBitmapImageRep] = []
    for withCandidates in [false, true] {
        if withCandidates {
            CandidatePanel.shared.show(candidates: ["在", "再", "載"], highlighted: 0, focus: line, near: NSRect(x: 200, y: 400, width: 1, height: 20))
        } else {
            CandidatePanel.shared.show(focus: line, near: NSRect(x: 200, y: 400, width: 1, height: 20))
        }
        guard let view = CandidatePanel.shared.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
        view.cacheDisplay(in: view.bounds, to: image)
        images.append(image)
    }
    let width = images.map(\.pixelsWide).max() ?? 0, height = images.reduce(0) { $0 + $1.pixelsHigh + 20 }
    let canvas = NSImage(size: NSSize(width: width + 40, height: height + 20))
    canvas.lockFocus()
    NSColor.white.setFill()
    NSRect(origin: .zero, size: canvas.size).fill()
    var y = CGFloat(height)
    for image in images {
        y -= CGFloat(image.pixelsHigh)
        image.draw(in: NSRect(x: 20, y: y, width: CGFloat(image.pixelsWide), height: CGFloat(image.pixelsHigh)))
        y -= 20
    }
    canvas.unlockFocus()
    guard let data = canvas.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) else { exit(1) }
    try? data.write(to: URL(fileURLWithPath: path))
    CandidatePanel.shared.hide()
    exit(0)

case "--register":
    let status = TISRegisterInputSource(Bundle.main.bundleURL as CFURL)
    print(status == noErr ? "已登記" : "登記失敗（OSStatus \(status)）")
    exit(status == noErr ? 0 : 1)

case "--enable":
    // 等同在「系統設定 → 鍵盤 → 輸入方式」手動加入。由使用者自己執行。
    let filter = [kTISPropertyBundleID as String: Bundle.main.bundleIdentifier ?? ""] as CFDictionary
    let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] ?? []
    guard !sources.isEmpty else {
        print("系統不認得這個輸入法，請先執行 --register")
        exit(1)
    }
    let failed = sources.map { TISEnableInputSource($0) }.filter { $0 != noErr }
    print(failed.isEmpty ? "已加入輸入方式" : "加入失敗（OSStatus \(failed[0])）")
    exit(failed.isEmpty ? 0 : 1)

case "--check-update":
    // 立刻檢查並安裝新版；常駐中的輸入法會被結束，下次切過去時啟動新版。
    let message = Updater.checkAndInstall()
    print(message)
    if Updater.pendingRestart {
        let me = ProcessInfo.processInfo.processIdentifier
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        where app.processIdentifier != me {
            app.terminate()
        }
    }
    exit(0)

case "--version":
    print(Updater.currentVersion)
    exit(0)

case "--predict":
    guard let text = CommandLine.arguments.dropFirst(2).first else {
        print("用法：WolfZhuyin --predict <前文>")
        exit(2)
    }
    guard ModelPredictor.isAvailable else {
        print("本機模型不可用（需要 macOS 26 並開啟 Apple Intelligence）")
        exit(1)
    }
    let lexicon = try! Lexicon(contentsOf: Bundle.main.resourceURL!.appendingPathComponent("data.txt"))
    let started = Date()
    let task = ModelPredictor.predict(after: text, isKnown: { lexicon.contains($0) }) { predictions in
        print(String(format: "%.2f 秒", Date().timeIntervalSince(started)), predictions.joined(separator: "｜"))
    }
    Task {
        await task?.value
        print(String(format: "%.2f 秒 結束", Date().timeIntervalSince(started)))
        exit(0)
    }
    RunLoop.main.run()

case "--status":
    guard let source = installedSource() else {
        print("系統不認得這個輸入法")
        exit(1)
    }
    let enabled = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsEnabled)
        .map { Unmanaged<CFBoolean>.fromOpaque($0).takeUnretainedValue() == kCFBooleanTrue } ?? false
    print("系統認得這個輸入法，\(enabled ? "已啟用" : "尚未啟用")")
    exit(0)

default:
    break
}

let lexiconURL = Bundle.main.resourceURL!.appendingPathComponent("data.txt")
let sharedLexicon = try! Lexicon(contentsOf: lexiconURL)
let sharedStores = Preferences.Stores.inApplicationSupport()

let server = IMKServer(
    name: Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String,
    bundleIdentifier: Bundle.main.bundleIdentifier
)
Updater.start()
debugLog("server started name=\(Bundle.main.infoDictionary?["InputMethodConnectionName"] ?? "nil") server=\(String(describing: server))")
NSApplication.shared.run()
