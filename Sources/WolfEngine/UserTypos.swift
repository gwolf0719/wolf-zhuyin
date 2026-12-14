import Foundation

/// 使用者個人的打錯習慣：「打錯的按鍵 → 原本想打的按鍵」各出現幾次。
/// 來源是「退格刪掉、馬上重打成很像的東西」這個動作。只存在本機。
public final class UserTypos: @unchecked Sendable {
    private let lock = NSLock()
    private var corrections: [String: [String: Int]] = [:] {
        didSet {
            cachedHabits = Self.habits(in: corrections)
            cachedStray = Self.strayKeys(in: corrections)
        }
    }
    /// 每打一個鍵都會查好幾次，所以存起來，紀錄變動時才重算。
    private var cachedHabits: Set<Kind> = []
    private var cachedStray: Set<Character> = []
    private let file: JSONFile<[String: [String: Int]]>

    /// 同一個錯至少更正過這麼多次才自動套用。打錯的按鍵裡有數字聲調鍵（3 4 6 7）時一次就套用：
    /// 那串按鍵既不是正確的音節、也不是英文字（學的時候檢查過），又帶著聲調，幾乎一定是在打注音。
    /// 空白當一聲的要兩次，因為空白也是英文的分隔。
    public static let minimumCount = 2
    public static let minimumCountWithToneDigit = 1
    /// 某一類打錯（順序顛倒、多按一鍵、漏按一鍵）累計更正這麼多次，就當成使用者的習慣：
    /// 同類的打錯就算沒看過，也不必和旁邊的字成詞就修正。
    public static let habitThreshold = 3
    /// 同一個鍵被「多按」更正過這麼多次，就當成使用者常誤觸的鍵（數字鍵、空白）：
    /// 這種鍵平常不拿掉（可能是真的數字），常誤觸的才拿掉。
    public static let strayThreshold = 2

    /// 打錯的類型。
    public enum Kind: Sendable, CaseIterable {
        /// 同樣的鍵、順序不對（uv84 → vu84）。
        case reordered
        /// 多按了一個鍵（urup4 → rup4）。
        case extraKey
        /// 少按了一個鍵（ho4 → hjo4）。
        case missingKey
        /// 聲調鍵按到隔壁鍵（想按 4 按成 5）。
        case toneNeighbor
    }
    /// 最多記這麼多種打錯的按鍵；超過時丟掉最少發生的。
    public static let maximumEntries = 2000

    /// 每一次更正發生的時間，一行一筆（`秒數<Tab>打錯<Tab>想打`），放在 `typos.json` 旁邊的 `typos-log.tsv`。
    /// 轉換不讀它，只給 `wolf typos` 回頭看「最近幾天錯了什麼」。只存在本機。
    private let logURL: URL?
    private let logQueue = DispatchQueue(label: "tw.foso.WolfZhuyin.typo-log", qos: .utility)
    /// 時間紀錄超過這個大小，下次啟動時只留後半。
    public static let maximumLogBytes = 512 * 1024

    public struct LogEntry: Sendable, Equatable {
        public let date: Date
        public let mistyped: String
        public let intended: String
    }

    /// 讀出時間紀錄（舊到新）。`fileURL` 是 `typos.json` 的位置。
    public static func log(besides fileURL: URL) -> [LogEntry] {
        let url = fileURL.deletingLastPathComponent().appendingPathComponent("typos-log.tsv")
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return content.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, let seconds = TimeInterval(fields[0]) else { return nil }
            return LogEntry(date: Date(timeIntervalSince1970: seconds), mistyped: String(fields[1]), intended: String(fields[2]))
        }
    }

    private func appendToLog(mistyped: String, intended: String, at date: Date) {
        guard let logURL, !mistyped.contains(where: { "\t\n".contains($0) }), !intended.contains(where: { "\t\n".contains($0) }) else { return }
        let line = Data("\(Int(date.timeIntervalSince1970))\t\(mistyped)\t\(intended)\n".utf8)
        logQueue.async {
            // 寫入失敗不影響打字。
            try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line)
            } else {
                try? line.write(to: logURL, options: .atomic)
            }
        }
    }

    /// 時間紀錄太大時只留後半（啟動時檢查一次）。
    private func trimLog() {
        guard let logURL else { return }
        logQueue.async {
            guard let existing = try? Data(contentsOf: logURL), existing.count > Self.maximumLogBytes,
                  let cut = existing[(existing.count / 2)...].firstIndex(of: 0x0A) else { return }
            try? existing[(cut + 1)...].write(to: logURL, options: .atomic)
        }
    }

    /// - Parameter fileURL: 儲存位置（JSON）；nil 表示只放在記憶體（測試用）。
    public init(fileURL: URL? = nil) {
        file = JSONFile(url: fileURL)
        logURL = fileURL?.deletingLastPathComponent().appendingPathComponent("typos-log.tsv")
        trimLog()
        corrections = file.load() ?? [:]
        // 初始化時 didSet 不會觸發，要自己算。
        cachedHabits = Self.habits(in: corrections)
        cachedStray = Self.strayKeys(in: corrections)
    }

    /// 只放在記憶體、內容直接給定（評測工具用）。
    public init(corrections: [String: [String: Int]]) {
        file = JSONFile(url: nil)
        logURL = nil
        self.corrections = corrections
        cachedHabits = Self.habits(in: corrections)
        cachedStray = Self.strayKeys(in: corrections)
    }

    /// 目前所有的更正紀錄。
    public var all: [String: [String: Int]] { lock.withLock { corrections } }

    /// 刪掉一筆打錯紀錄。
    public func remove(mistyped: String, intended: String) {
        lock.withLock {
            corrections[mistyped]?[intended] = nil
            if corrections[mistyped]?.isEmpty == true { corrections[mistyped] = nil }
        }
        file.save { [self] in lock.withLock { corrections } }
        // 使用者刪掉的紀錄，時間紀錄裡也不留。
        guard let logURL else { return }
        logQueue.async {
            guard let content = try? String(contentsOf: logURL, encoding: .utf8) else { return }
            let suffix = "\t\(mistyped)\t\(intended)"
            let kept = content.split(separator: "\n").filter { !$0.hasSuffix(suffix) }
            try? Data(kept.map { $0 + "\n" }.joined().utf8).write(to: logURL, options: .atomic)
        }
    }

    /// 等排定的寫入完成。
    public func flush() {
        file.flush()
        logQueue.sync {}
    }

    public func learn(mistyped: String, intended: String, at date: Date = Date()) {
        guard mistyped.count <= 8, intended.count <= 8 else { return }
        appendToLog(mistyped: mistyped, intended: intended, at: date)
        lock.withLock {
            corrections[mistyped, default: [:]][intended, default: 0] += 1
            if corrections.count > Self.maximumEntries {
                let keep = corrections.sorted { $0.value.values.reduce(0, +) > $1.value.values.reduce(0, +) }
                    .prefix(Self.maximumEntries * 9 / 10)
                corrections = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
            }
        }
        file.save { [self] in lock.withLock { corrections } }
    }

    /// 這串按鍵若是使用者常犯的錯，回傳他原本想打的按鍵。
    public func intended(for mistyped: String) -> String? {
        lock.withLock {
            let minimum = mistyped.contains { "3467".contains($0) } ? Self.minimumCountWithToneDigit : Self.minimumCount
            guard let best = corrections[mistyped]?.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }),
                  best.value >= minimum else { return nil }
            return best.key
        }
    }

    /// 更正過（一次也算）的打錯想打的按鍵。次數還不到自動套用的門檻，所以只在和旁邊的字成詞時採用。
    public func observed(for mistyped: String) -> String? {
        lock.withLock { corrections[mistyped]?.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key }
    }

    /// 這串更正過的打錯成詞時，可不可以蓋掉本來能原樣輸出的數字或符號鍵（主014 → 主辦、馬;g4 → 馬上）。
    /// 按鍵變少的只有兩種可以：同一個鍵連按兩次（55k4 想打「這」）、開頭多按一個數字而且重複更正過（12.␠ 想打「都」）。
    /// 只更正過一次的開頭數字（1台中）可能是真的數字，只放 ↓。
    /// 全是數字的兩個鍵（24、13 多半是數字）要更正過至少 `minimumCount` 次才算（28家 → 大家）。
    public func mayCoverRawKeys(_ mistyped: String) -> Bool {
        lock.withLock {
            guard let best = corrections[mistyped]?.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { return false }
            let keys = Array(mistyped)
            if best.key.count == keys.count - 1,
               keys.indices.dropFirst().contains(where: { keys[$0] == keys[$0 - 1] && String(keys[..<$0] + keys[($0 + 1)...]) == best.key }) {
                return true
            }
            // 開頭多按一個數字（12.␠ 想打「都」）：重複更正過才算（使用者 2026-12-14 決定自動修）。
            if best.key.count == keys.count - 1, keys[0].isNumber, String(keys.dropFirst()) == best.key {
                return best.value >= Self.minimumCount
            }
            guard best.key.count >= keys.count else { return false }
            return keys.contains(where: { !$0.isNumber }) || keys.count >= 3 || best.value >= Self.minimumCount
        }
    }

    /// 這串更正過的打錯是不是「開頭多按一個數字」（12.␠ → 2.␠）。這種只在前面不是數字時才修（112.␠ 的 1 是真的數字）。
    public func dropsLeadingDigit(_ mistyped: String) -> Bool {
        guard let first = mistyped.first, first.isNumber else { return false }
        return lock.withLock {
            corrections[mistyped]?.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key == String(mistyped.dropFirst())
        }
    }

    /// 這串按鍵是不是使用者更正過至少 `minimumCount` 次的「順序顛倒」（9y4 → y94）。
    /// 按鍵一個都沒少、又重複更正過，證據夠強：就算開頭那個數字或符號鍵本來可以原樣輸出（9字），也當成打錯。
    /// 至少要有一個字母鍵，全是數字的（823）仍然當數字。
    public func isConfirmedReorder(_ mistyped: String) -> Bool {
        guard mistyped.contains(where: \.isLetter) else { return false }
        return lock.withLock {
            guard let best = corrections[mistyped]?.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { return false }
            return best.value >= Self.minimumCount && best.key.sorted() == mistyped.sorted()
        }
    }

    /// 使用者習慣犯的打錯類型：同一類累計更正至少 `habitThreshold` 次。
    public var habits: Set<Kind> { lock.withLock { cachedHabits } }

    /// 使用者常多按的鍵（同一個鍵累計多按更正至少 `strayThreshold` 次）。
    public var strayKeys: Set<Character> { lock.withLock { cachedStray } }

    private static func strayKeys(in corrections: [String: [String: Int]]) -> Set<Character> {
        var counts: [Character: Int] = [:]
        for (mistyped, intended) in corrections {
            let typed = Array(mistyped)
            for (text, count) in intended where kind(typed, Array(text)) == .extraKey {
                let target = Array(text)
                // 多出來的那一個鍵：拿掉後剛好等於想打的。
                if let index = typed.indices.first(where: { index in
                    var trimmed = typed
                    trimmed.remove(at: index)
                    return trimmed == target
                }) { counts[typed[index], default: 0] += count }
            }
        }
        return Set(counts.filter { $0.value >= strayThreshold }.keys)
    }

    private static func habits(in corrections: [String: [String: Int]]) -> Set<Kind> {
        var counts: [Kind: Int] = [:]
        for (mistyped, intended) in corrections {
            for (text, count) in intended {
                if let kind = kind(Array(mistyped), Array(text)) { counts[kind, default: 0] += count }
            }
        }
        return Set(counts.filter { $0.value >= habitThreshold }.keys)
    }

    static func kind(_ mistyped: [Character], _ intended: [Character]) -> Kind? {
        guard mistyped != intended else { return nil }
        if mistyped.sorted() == intended.sorted() { return .reordered }
        func dropsOne(_ longer: [Character], _ shorter: [Character]) -> Bool {
            longer.count == shorter.count + 1 && longer.indices.contains { index in
                var trimmed = longer
                trimmed.remove(at: index)
                return trimmed == shorter
            }
        }
        if dropsOne(mistyped, intended) { return .extraKey }
        if dropsOne(intended, mistyped) { return .missingKey }
        if mistyped.count == intended.count {
            let differences = zip(mistyped, intended).filter { $0 != $1 }
            if differences.count == 1, let (typed, wanted) = differences.first,
               "3467".contains(wanted), Dachen.neighbors[wanted]?.contains(typed) == true { return .toneNeighbor }
        }
        return nil
    }

    /// 兩串按鍵是否像「同一個音節打錯了」：順序不同、差一個鍵、少一個鍵或多一個鍵。
    /// 用來分辨「更正手誤」和「改變主意換一個字」。
    static func looksLikeSameSyllable(_ mistyped: [Character], _ intended: [Character]) -> Bool {
        guard mistyped != intended else { return false }
        if mistyped.sorted() == intended.sorted() { return true }
        if mistyped.count == intended.count {
            return zip(mistyped, intended).filter { $0 != $1 }.count == 1
        }
        let (shorter, longer) = mistyped.count < intended.count ? (mistyped, intended) : (intended, mistyped)
        guard longer.count == shorter.count + 1 else { return false }
        return longer.indices.contains { index in
            var trimmed = longer
            trimmed.remove(at: index)
            return trimmed == shorter
        }
    }
}
