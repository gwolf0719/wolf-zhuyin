import Foundation
import WolfEngine

let usage = """
用法：
  wolf type <按鍵>      把按鍵序列轉成文字，例如 wolf type "su3cl3hello "
  wolf keys <文字>      把文字反推成按鍵序列
  wolf eval <檔案>...   跑評測集（每行一句期望輸出，# 開頭為註解）
  wolf steps <文字>     一鍵一鍵打，印出每一步組字區的樣子
  wolf stability <檔案>... 列出打字途中中英被改判的句子
  wolf personal [-v]    用本機的學習紀錄評測（打錯還原率、常用詞組轉換）
  wolf ptype <按鍵>...  和 type 一樣，但套上本機學習紀錄（輸入法實際的結果），並列出 ↓ 前三個候選
  wolf typos [天數]     列出最近幾天（預設 2）更正過的打錯，以及現在套上本機紀錄會打出什麼
  wolf bench <檔案>...  一鍵一鍵打評測句，量每一鍵轉換要多久（接上本機學習紀錄，只讀不寫）
詞庫路徑預設 Data/mcbopomofo/data.txt，可用環境變數 WOLF_LEXICON 覆蓋。
"""

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 || arguments.first == "personal" || arguments.first == "predictions" || arguments.first == "typos" else {
    print(usage)
    exit(2)
}

let lexiconPath = ProcessInfo.processInfo.environment["WOLF_LEXICON"] ?? "Data/mcbopomofo/data.txt"
var segmenter: Segmenter
do {
    segmenter = Segmenter(lexicon: try Lexicon(contentsOf: URL(fileURLWithPath: lexiconPath)))
    // 調參用：WOLF_WEIGHT_chineseWord=-1、WOLF_WEIGHT_context=0 這類環境變數暫時覆蓋權重。
    let environment = ProcessInfo.processInfo.environment
    if let value = environment["WOLF_WEIGHT_chineseWord"].flatMap(Double.init) { segmenter.weights.chineseWord = value }
    if let value = environment["WOLF_WEIGHT_historyBonus"].flatMap(Double.init) { segmenter.weights.historyBonus = value }
    if let value = environment["WOLF_WEIGHT_historyBonusLimit"].flatMap(Double.init) { segmenter.weights.historyBonusLimit = value }
    if let value = environment["WOLF_WEIGHT_historyInternal"].flatMap(Double.init) { segmenter.weights.historyInternal = value }
    if let value = environment["WOLF_WEIGHT_context"].flatMap(Double.init) { segmenter.weights.context = value }
} catch {
    FileHandle.standardError.write(Data("讀不到詞庫 \(lexiconPath)：\(error.localizedDescription)\n".utf8))
    exit(1)
}
let evaluation = Evaluation(segmenter: segmenter)

switch arguments[0] {
case "type":
    let segments = segmenter.segment(arguments[1])
    print(segments.map(\.text).joined())
    print(segments.map { "[\($0.language == .chinese ? "中" : "英") \($0.text)]" }.joined(separator: " "))

case "keys":
    guard let typed = evaluation.type(arguments[1]) else {
        print("詞庫裡查不到其中某些字")
        exit(1)
    }
    print(typed.keys)

case "eval":
    var total = 0, languageCorrect = 0, textCorrect = 0, skipped = 0
    // WOLF_PERSONAL=1：按鍵照標準打法，轉換套上本機學習紀錄，看學習有沒有把句子改壞。
    let evaluator = ProcessInfo.processInfo.environment["WOLF_PERSONAL"] == nil
        ? evaluation : Evaluation(segmenter: personalSegmenter())
    for path in arguments.dropFirst() {
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
            FileHandle.standardError.write(Data("讀不到 \(path)\n".utf8))
            exit(1)
        }
        for line in content.split(separator: "\n") where !line.hasPrefix("#") {
            guard let outcome = evaluator.run(String(line)) else {
                skipped += 1
                print("略過（詞庫查不到字）：\(line)")
                continue
            }
            total += 1
            if outcome.languageCorrect { languageCorrect += 1 }
            if outcome.textCorrect { textCorrect += 1 }
            if !outcome.languageCorrect {
                print("中英判錯：\(outcome.expected)\n    按鍵 \(outcome.keys)\n    得到 \(outcome.actual)")
            } else if !outcome.textCorrect {
                print("選字不同：\(outcome.expected)\n    得到 \(outcome.actual)")
            }
        }
    }
    func percent(_ count: Int) -> String { String(format: "%.1f%%", total == 0 ? 0 : Double(count) * 100 / Double(total)) }
    print("----")
    print("句數 \(total)，略過 \(skipped)")
    print("中英判斷全對 \(languageCorrect)/\(total)（\(percent(languageCorrect))）")
    print("文字完全相同 \(textCorrect)/\(total)（\(percent(textCorrect))）")

case "steps":
    // 一鍵一鍵打一句話，印出每一步組字區的樣子。
    guard let result = evaluation.stability(arguments[1]) else { exit(1) }
    print(result.steps.joined(separator: " | "))

case "candidates":
    // 游標在結尾時按 ↓ 會列出什麼，以及按 ↑ 會停在哪些按鍵位置。
    print(segmenter.candidates(arguments[1]).map { "\($0.text)@\($0.start)" }.joined(separator: " "))
    print("可疑位置：\(segmenter.doubtfulStops(arguments[1]))")

case "predictions":
    // 預測準不準：預測顯示時，第一個建議有幾成真的是接下來的內容。
    // 詞庫來源用評測句子量；個人紀錄用本機的用詞統計量（同一段前文後面，最常見的那個詞佔幾成）。
    var shown = 0, hit = 0
    for file in ["Eval/dev.txt", "Eval/test.txt"] {
        guard let content = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
        for line in content.split(separator: "\n") where !line.hasPrefix("#") {
            let characters = Array(line)
            for index in characters.indices.dropFirst(2) {
                guard let first = segmenter.predictions(following: String(characters[..<index])).first else { continue }
                shown += 1
                if String(characters[index...]).hasPrefix(first) { hit += 1 }
            }
        }
    }
    print("詞庫來源：顯示 \(shown) 次，第一個建議命中 \(hit) 次（\(shown == 0 ? 0 : hit * 100 / shown)%）")
    let directory = ProcessInfo.processInfo.environment["WOLF_DATA"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/WolfZhuyin")
    let history = UserHistory(fileURL: directory.appendingPathComponent("history.json"))
    var all = (shown: 0, hit: 0), confident = (shown: 0, hit: 0)
    for (context, followers) in history.all {
        let total = followers.values.reduce(0, +)
        guard let top = followers.values.max(), top >= UserHistory.minimumCount else { continue }
        all.shown += total
        all.hit += top
        if history.confident(after: context) != nil {
            confident.shown += total
            confident.hit += top
        }
    }
    func percent(_ pair: (shown: Int, hit: Int)) -> Int { pair.shown == 0 ? 0 : pair.hit * 100 / pair.shown }
    print("個人紀錄（全部）：顯示 \(all.shown) 次，命中 \(all.hit) 次（\(percent(all))%）")
    print("個人紀錄（只算有把握的）：顯示 \(confident.shown) 次，命中 \(confident.hit) 次（\(percent(confident))%）")
    print("註：個人紀錄的數字是拿同一份紀錄回頭算的，會比實際樂觀。")

case "personal":
    // 用本機的學習紀錄評測（只在這台電腦跑，紀錄不離開本機、不進版本庫）。
    let directory = ProcessInfo.processInfo.environment["WOLF_DATA"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/WolfZhuyin")
    let verbose = arguments.dropFirst().contains("-v")
    let typos = UserTypos(fileURL: directory.appendingPathComponent("typos.json")).all
    var generic = 0, withHabits = 0, inUse = 0, inUseCount = 0, total = 0
    var actualSegmenter = segmenter
    actualSegmenter.typos = UserTypos(corrections: typos)
    for (mistyped, intended) in typos.sorted(by: { $0.key < $1.key }) {
        guard let target = intended.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key else { continue }
        let expected = segmenter.segment(target).map(\.text).joined()
        // 一般規則：不給個人紀錄。
        let plain = segmenter.segment(mistyped).map(\.text).joined()
        // 加上習慣：用「其他」紀錄算出來的習慣，不含這一筆本身，看它能不能類推到沒看過的錯。
        var others = typos
        others[mistyped] = nil
        var personal = segmenter
        personal.typos = UserTypos(corrections: others)
        let habitual = personal.segment(mistyped).map(\.text).joined()
        // 實際使用：全部紀錄都在（含這一筆本身），也就是下次再打出同一個錯時會看到的結果。
        let actual = actualSegmenter.segment(mistyped).map(\.text).joined()
        let count = intended.values.reduce(0, +)
        if plain == expected { generic += 1 }
        if habitual == expected { withHabits += 1 }
        if actual == expected { inUse += 1; inUseCount += count }
        total += count
        if verbose { print("打錯 \(mistyped) → 想打 \(expected)（\(target)，\(count) 次）：一般規則「\(plain)」、加上習慣「\(habitual)」、實際「\(actual)」\(actual == expected ? "" : " ✗")") }
    }
    print("打錯紀錄 \(typos.count) 筆：一般規則修好 \(generic)，加上習慣（不含該筆本身，看類推）修好 \(withHabits)")
    print("實際使用（含該筆本身）：修好 \(inUse) 筆；以發生次數算 \(inUseCount)／\(total)")

    // 放進常用詞裡：單獨一個字沒修好的打錯，放進含那個音的常用兩字詞（每筆最多 5 個詞）再打一次。
    // 打字時打錯多半夾在句子裡，旁邊的字能佐證，所以這個數字比單獨一個字更接近實際感受。
    var wordsByReading: [String: [Lexicon.Entry]] = [:]
    for (reading, entries) in segmenter.lexicon.entries {
        let parts = reading.split(separator: "-")
        guard parts.count == 2, let entry = entries.first, entry.score > -5.5 else { continue }
        for part in Set(parts) { wordsByReading[String(part), default: []].append(entry) }
    }
    var inWords = 0, inWordsFixed = 0
    for (mistyped, intended) in typos.sorted(by: { $0.key < $1.key }) {
        guard let target = intended.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key,
              actualSegmenter.segment(mistyped).map(\.text).joined() != segmenter.segment(target).map(\.text).joined(),
              let reading = Dachen.reading(of: target) else { continue }
        let words = (wordsByReading[reading] ?? []).sorted { ($0.score, $0.text) > ($1.score, $1.text) }.prefix(5)
        for word in words {
            guard let typed = evaluation.type(word.text), segmenter.segment(typed.keys).map(\.text).joined() == word.text else { continue }
            let keys: String
            if typed.keys.hasPrefix(target) { keys = mistyped + typed.keys.dropFirst(target.count) }
            else if typed.keys.hasSuffix(target) { keys = typed.keys.dropLast(target.count) + mistyped }
            else { continue }
            let actual = actualSegmenter.segment(keys).map(\.text).joined()
            inWords += 1
            if actual == word.text { inWordsFixed += 1 } else if verbose { print("詞裡 \(keys) → 想打 \(word.text)，實際「\(actual)」") }
        }
    }
    print("放進常用詞裡（單字沒修好的那些）：\(inWordsFixed)／\(inWords)")

    // 反方向：正確的輸入套上個人紀錄後，不可以被改掉。詞庫常用詞與評測句子各打一次比較。
    var personal = segmenter
    personal.typos = UserTypos(corrections: typos)
    var checked = 0
    var changed: [String] = []
    var samples: [String] = []
    for entries in segmenter.lexicon.entries.values {
        if let entry = entries.first, entry.score > -5.5 { samples.append(entry.text) }
    }
    for path in ["Eval/dev.txt", "Eval/test.txt"] {
        if let content = try? String(contentsOfFile: path, encoding: .utf8) {
            samples += content.split(separator: "\n").filter { !$0.hasPrefix("#") }.map(String.init)
        }
    }
    for text in samples {
        guard let typed = evaluation.type(text) else { continue }
        checked += 1
        let plain = segmenter.segment(typed.keys).map(\.text).joined()
        let mine = personal.segment(typed.keys).map(\.text).joined()
        if plain != mine { changed.append("\(typed.keys)：\(plain) → \(mine)") }
    }
    print("正確輸入 \(checked) 筆：套上個人紀錄後結果改變 \(changed.count) 筆")
    if verbose { changed.prefix(60).forEach { print("    " + $0) } }

    // 同一批正確輸入，套上「全部」個人紀錄（選字、用詞、打錯）：原本對的被學習改錯幾筆。
    // 選字紀錄記的是「前一個字＋選的字」，選過一次就固定，最容易把別的句子帶壞。
    let everything = personalSegmenter()
    var spoiled: [String] = []
    for text in samples {
        guard let typed = evaluation.type(text) else { continue }
        let plain = segmenter.segment(typed.keys).map(\.text).joined()
        let mine = everything.segment(typed.keys).map(\.text).joined()
        if plain == text, mine != text { spoiled.append("\(text) → \(mine)") }
    }
    print("正確輸入 \(checked) 筆：套上全部個人紀錄後，原本對的被改錯 \(spoiled.count) 筆")
    if verbose { spoiled.prefix(200).forEach { print("    改錯 " + $0) } }

    let history = UserHistory(fileURL: directory.appendingPathComponent("history.json")).all
    var phrases = 0, phrasesCorrect = 0
    for (context, followers) in history where context.count == 2 && !context.contains(where: \.isASCII) {
        for (next, count) in followers where count >= UserHistory.minimumCount && !next.contains(where: \.isASCII) {
            guard let outcome = evaluation.run(context + next) else { continue }
            phrases += 1
            if outcome.textCorrect { phrasesCorrect += 1 } else if verbose { print("用詞 \(outcome.expected) → \(outcome.actual)") }
        }
    }
    // 接上用詞紀錄之後：選字會偏好自己打過的搭配。
    var learned = segmenter
    learned.history = UserHistory(fileURL: directory.appendingPathComponent("history.json"))
    let learnedEvaluation = Evaluation(segmenter: learned)
    var learnedCorrect = 0
    for (context, followers) in history where context.count == 2 && !context.contains(where: \.isASCII) {
        for (next, count) in followers where count >= UserHistory.minimumCount && !next.contains(where: \.isASCII) {
            guard let outcome = learnedEvaluation.run(context + next) else { continue }
            if outcome.textCorrect { learnedCorrect += 1 } else if verbose { print("用詞（接上紀錄後仍錯）\(outcome.expected) → \(outcome.actual)") }
        }
    }
    print("常用詞組 \(phrases) 組（出現至少 \(UserHistory.minimumCount) 次）：沒有個人紀錄時轉換正確 \(phrasesCorrect)，接上用詞紀錄後 \(learnedCorrect)")

case "stability":
    // 一鍵一鍵打評測句，列出已顯示的中文或英文後來又被改判的情況。
    var total = 0, unstable = 0
    let evaluator = ProcessInfo.processInfo.environment["WOLF_PERSONAL"] == nil
        ? evaluation : Evaluation(segmenter: personalSegmenter())
    for path in arguments.dropFirst() {
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { exit(1) }
        for line in content.split(separator: "\n") where !line.hasPrefix("#") {
            guard let result = evaluator.stability(String(line)) else { continue }
            total += 1
            guard !result.flips.isEmpty else { continue }
            unstable += 1
            print("\(line)（按鍵 \(result.keys)）")
            for step in Set(result.flips.map(\.step)).sorted() {
                print("    第 \(step) 鍵：\(result.steps[max(step - 2, 0)]) → \(result.steps[step - 1])")
            }
        }
    }
    print("----\n句數 \(total)，打字途中有改判的 \(unstable) 句")

case "ptype":
    // 和 type 一樣，但套上這台電腦的學習紀錄（輸入法實際用的），並列出 ↓ 的前幾個候選。紀錄只讀。
    let personal = personalSegmenter()
    // 送出的結果要走和輸入法一樣的 Composer（送出時會補聲調：我su → 我你），不能只看轉換。
    // Composer 送出時會寫用詞紀錄，所以接到暫存目錄裡的紀錄複本。
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("wolf-ptype-\(ProcessInfo.processInfo.processIdentifier)")
    try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    for name in ["user-phrases.json", "history.json"] {
        try? FileManager.default.copyItem(at: personalDirectory().appendingPathComponent(name), to: scratch.appendingPathComponent(name))
    }
    var typing = personal
    typing.userPhrases = UserPhrases(fileURL: scratch.appendingPathComponent("user-phrases.json"))
    typing.history = UserHistory(fileURL: scratch.appendingPathComponent("history.json"))
    for keys in arguments.dropFirst() {
        var composer = Composer(segmenter: typing)
        let committed = (keys.map { composer.handle(.character($0)).commit } + [composer.handle(.enter).commit]).compactMap { $0 }.joined()
        let text = personal.segment(keys, showPending: true).map(\.text).joined() + "／送出 " + committed
        let top = personal.candidates(keys).prefix(3).map(\.text).joined(separator: " ")
        print("\(keys) → \(text)　↓ \(top)")
    }

case "typos":
    // 最近幾天更正過的打錯（時間紀錄從 2026-12-01 起才有），以及現在會不會被修好。紀錄只讀。
    let days = arguments.dropFirst().first.flatMap(Double.init) ?? 2
    let directory = ProcessInfo.processInfo.environment["WOLF_DATA"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/WolfZhuyin")
    let recent = UserTypos.log(besides: directory.appendingPathComponent("typos.json"))
        .filter { $0.date > Date().addingTimeInterval(-days * 86400) }
    let personal = personalSegmenter()
    var groups: [String: (count: Int, last: Date)] = [:]
    for entry in recent {
        let key = entry.mistyped + "\t" + entry.intended
        groups[key] = ((groups[key]?.count ?? 0) + 1, entry.date)
    }
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd HH:mm"
    var fixed = 0
    for (key, value) in groups.sorted(by: { ($0.value.count, $0.value.last) > ($1.value.count, $1.value.last) }) {
        let parts = key.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        let wanted = segmenter.segment(parts[1]).map(\.text).joined()
        let now = personal.segment(parts[0]).map(\.text).joined()
        if now == wanted { fixed += 1 }
        print("\(now == wanted ? "✓" : "✗") \(value.count) 次　\(parts[0]) → 想打 \(wanted)（\(parts[1])），現在打出「\(now)」　最後 \(formatter.string(from: value.last))")
    }
    print("最近 \(days.formatted()) 天更正 \(recent.count) 次、\(groups.count) 種，其中現在已會修好 \(fixed) 種")

case "bench":
    // 量打字反應速度：每打一鍵，外殼都要重新轉換整段組字區。學習紀錄只讀，不會寫回。
    let personal = personalSegmenter()
    var timings: [(seconds: Double, length: Int)] = []
    for path in arguments.dropFirst() {
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { exit(1) }
        for line in content.split(separator: "\n") where !line.hasPrefix("#") {
            guard let typed = evaluation.type(String(line)) else { continue }
            let keys = Array(typed.keys)
            for length in 1...keys.count {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = personal.segment(String(keys[..<length]), showPending: true)
                timings.append((Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9, length))
            }
        }
    }
    let sorted = timings.map(\.seconds).sorted()
    func milliseconds(_ fraction: Double) -> String {
        String(format: "%.2f", sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))] * 1000)
    }
    print("按鍵 \(sorted.count) 次：中位數 \(milliseconds(0.5)) ms、p90 \(milliseconds(0.9)) ms、p99 \(milliseconds(0.99)) ms、最慢 \(milliseconds(1)) ms")
    for bucket in stride(from: 0, to: 60, by: 10) {
        let inBucket = timings.filter { $0.length > bucket && $0.length <= bucket + 10 }.map(\.seconds).sorted()
        guard !inBucket.isEmpty else { continue }
        print(String(format: "  組字區 %2d–%2d 鍵：中位數 %.2f ms、最慢 %.2f ms（%d 次）", bucket + 1, bucket + 10,
                     inBucket[inBucket.count / 2] * 1000, inBucket.last! * 1000, inBucket.count))
    }

default:
    print(usage)
    exit(2)
}

/// 套上這台電腦學習紀錄的轉換器（只讀，不會寫回）。WOLF_DATA 可指定別的資料夾。
func personalDirectory() -> URL {
    ProcessInfo.processInfo.environment["WOLF_DATA"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/WolfZhuyin")
}

@MainActor func personalSegmenter() -> Segmenter {
    let directory = personalDirectory()
    var personal = segmenter
    personal.userPhrases = UserPhrases(fileURL: directory.appendingPathComponent("user-phrases.json"))
    personal.history = UserHistory(fileURL: directory.appendingPathComponent("history.json"))
    personal.typos = UserTypos(corrections: UserTypos(fileURL: directory.appendingPathComponent("typos.json")).all)
    return personal
}
