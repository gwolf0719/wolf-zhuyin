import Foundation

/// 使用者實際送出過的內容裡，「某段前文 → 接下來的詞」出現幾次，用來預測接下來要打什麼。
/// 只存在本機。參考型別，所有輸入視窗共用。
public final class UserHistory: @unchecked Sendable {
    private let lock = NSLock()
    private var following: [String: [String: Int]] = [:]
    private let file: JSONFile<[String: [String: Int]]>

    /// 出現至少這麼多次才拿來預測，避免只打過一次的內容一直跳出來。
    public static let minimumCount = 2
    /// 最多記這麼多個前文；超過時丟掉總次數最少的一成。
    public static let maximumContexts = 5000
    /// 每個前文最多記這麼多種後續；超過時丟掉次數最少的。
    public static let maximumFollowersPerContext = 16
    /// 太長的後續不記（多半是整句英文或貼上的內容）。
    public static let maximumFollowerLength = 16

    /// 代表「一句話的開頭」的前文。不會跟真的前文撞名（那些不是空的就是字）。
    public static let sentenceStart = "^"

    /// 目前記了幾個前文。
    public var contextCount: Int { lock.withLock { following.count } }

    /// - Parameter fileURL: 儲存位置（JSON）；nil 表示只放在記憶體（測試用）。
    public init(fileURL: URL? = nil) {
        file = JSONFile(url: fileURL)
        // 舊版曾把選字窗選進來的注音符號（ㄍ、ㄧˇ）記成詞，會害之後的選字偏向那些符號；載入時丟掉。
        following = (file.load() ?? [:]).compactMapValues { followers in
            let kept = followers.filter { !Self.hasBopomofo($0.key) }
            return kept.isEmpty ? nil : kept
        }.filter { !Self.hasBopomofo($0.key) }
    }

    /// 含注音符號或聲調符號的不是詞（打到一半、或從選字窗選了注音符號）。
    static func hasBopomofo(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3105...0x312F).contains($0.value) || "ˊˇˋ˙".unicodeScalars.contains($0) }
    }

    /// 目前所有的用詞紀錄（評測工具用）。
    public var all: [String: [String: Int]] { lock.withLock { following } }

    /// 某段前文後面接某個詞，使用者打過幾次。選字時用來偏好他自己常用的搭配。
    public func count(after context: String, next: String) -> Int {
        lock.withLock { following[context]?[next] ?? 0 }
    }

    /// 每個詞總共打過幾次（不分前文）。第一次查的時候才算，之後跟著 `record` 累加。
    private var totals: [String: Int]?

    /// 這個詞使用者總共送出過幾次。選過的單字和詞庫最常見的字，用這個比誰才是他常用的。
    public func total(of word: String) -> Int {
        lock.withLock {
            if totals == nil {
                // 只看「前一個字」的紀錄（和句首）：前兩個字的紀錄是同一次打字的另一份，會重複算。
                var counts: [String: Int] = [:]
                for (context, followers) in following where context.count == 1 {
                    for (next, count) in followers { counts[next, default: 0] += count }
                }
                totals = counts
            }
            return totals?[word] ?? 0
        }
    }

    /// 使用者實際送出的內容裡，這幾個字相連出現過幾次（看第一個字後面接的紀錄）。
    /// 用來判斷選過的詞和詞庫的同音詞，他到底常用哪一個。
    public func usage(of text: String) -> Int {
        guard let first = text.first, text.count >= 2 else { return 0 }
        let rest = text.dropFirst()
        return lock.withLock {
            (following[String(first)] ?? [:]).reduce(0) { $0 + ($1.key.hasPrefix(rest) ? $1.value : 0) }
        }
    }

    /// 刪掉一筆用詞紀錄（某段前文後面接的某個詞）。

    public func remove(context: String, next: String) {
        lock.withLock {
            following[context]?[next] = nil
            totals = nil
            if following[context]?.isEmpty == true { following[context] = nil }
        }
        file.save { [self] in lock.withLock { following } }
    }

    /// 等排定的寫入完成。
    public func flush() { file.flush() }

    /// 查詢用的前文：結尾是英文字就用那個字；結尾是中文就用最後兩個字，再退而求其次用最後一個字。
    static func contextKeys(for words: some BidirectionalCollection<String>) -> [String] {
        guard let last = words.last else { return [] }
        if last.allSatisfy(\.isASCII) { return [last] }
        var run = ""
        for word in words.reversed() {
            guard !word.allSatisfy(\.isASCII) else { break }
            run = word + run
            if run.count >= 2 { break }
        }
        return run.count >= 2 ? [String(run.suffix(2)), String(run.suffix(1))] : [run]
    }

    /// 記下一句話。中文以「字」為位置來記：每個字的位置都記下「前兩個字 → 這個詞剩下的部分」。
    /// 不直接用詞當單位，因為同一段字有時被當成一個詞、有時被拆開（不好吃／不＋好吃）。
    public func record(_ words: [String]) {
        // 攤平成單位：中文一字一個、英文一個字一個；每個單位記住它所屬的詞在哪裡結束。
        var units: [(text: String, isChinese: Bool, wordEnd: Int)] = []
        for word in words where !Self.hasBopomofo(word) {
            if word.allSatisfy(\.isASCII) {
                units.append((word, false, units.count + 1))
            } else {
                let end = units.count + word.count
                for character in word { units.append((String(character), true, end)) }
            }
        }
        var pairs: [(String, String)] = []
        // 句子的第一個詞也記下來，送出一句之後可以預測下一句怎麼開頭。
        if let first = units.first { pairs.append((Self.sentenceStart, units[0..<first.wordEnd].map(\.text).joined())) }
        for index in units.indices.dropFirst() {
            let next = units[index..<units[index].wordEnd].map(\.text).joined()
            let previous = units[index - 1]
            if !previous.isChinese {
                pairs.append((previous.text, next))
            } else {
                pairs.append((previous.text, next))
                if index >= 2, units[index - 2].isChinese { pairs.append((units[index - 2].text + previous.text, next)) }
            }
        }
        guard !pairs.isEmpty else { return }
        lock.withLock {
            for (key, next) in pairs where next.count <= Self.maximumFollowerLength {
                var followers = following[key, default: [:]]
                followers[next, default: 0] += 1
                if key.count == 1, totals != nil { totals?[next, default: 0] += 1 }
                if followers.count > Self.maximumFollowersPerContext,
                   let weakest = followers.filter({ $0.key != next }).min(by: { ($0.value, $1.key) < ($1.value, $0.key) }) {
                    followers[weakest.key] = nil
                }
                following[key] = followers
            }
            if following.count > Self.maximumContexts {
                let keep = following.sorted { $0.value.values.reduce(0, +) > $1.value.values.reduce(0, +) }
                    .prefix(Self.maximumContexts * 9 / 10)
                following = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
            }
        }
        file.save { [self] in lock.withLock { following } }
    }

    /// 夠有把握才主動提示：這個後續至少出現這麼多次，而且佔這段前文所有後續的這個比例以上。
    /// 依據（2026-11-12，本機用詞統計）：不設門檻時第一個建議約 47% 命中；佔比過半的有六成到九成多，佔比不到三成的只有兩成。
    public static let confidentCount = 3
    public static let confidentShare = 0.5

    /// 這段前文（單一個鍵值）後面夠有把握的那個後續；沒有就是 nil。
    public func confident(after context: String) -> String? {
        lock.withLock {
            guard let followers = following[context],
                  let top = followers.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }),
                  top.value >= Self.confidentCount,
                  Double(top.value) >= Self.confidentShare * Double(followers.values.reduce(0, +)) else { return nil }
            return top.key
        }
    }

    /// 有把握的後續：先看較長的前文（前兩個字），再看前一個字。
    public func confident(afterWords words: [String]) -> String? {
        for key in Self.contextKeys(for: words) {
            if let next = confident(after: key) { return next }
        }
        return nil
    }

    /// 這段前文後面常接什麼，最常見的在前。次數相同時照字典序，讓結果固定。
    public func likely(after words: [String]) -> [String] {
        lock.withLock {
            var result: [String] = []
            for key in Self.contextKeys(for: words) {
                let ranked = (following[key] ?? [:]).filter { $0.value >= Self.minimumCount }
                    .sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
                for next in ranked where !result.contains(next) { result.append(next) }
            }
            return result
        }
    }
}
