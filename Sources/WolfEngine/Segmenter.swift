import Foundation
/// 把一串原始按鍵切成中文段與英文段，並給出各段的輸出文字。
///
/// 做法：按鍵位置之間拉三種邊（中文詞、英文詞、原樣輸出的單一按鍵），
/// 每條邊有 log10 分數，用動態規劃找總分最高的路徑。
public struct Segmenter: Sendable {
    public enum Language: Sendable { case chinese, english }

    public struct Segment: Sendable, Equatable {
        public let language: Language
        public let keys: Range<Int>
        public let text: String
    }

    public struct Weights: Sendable {
        /// 常用英文字。
        public var commonWord = -3.5
        /// 常用表裡夾數字的字（mp4、x86）：字母夾數字幾乎不會是打錯的注音，證據比一般英文字強。
        public var alphanumericWord = -2.0
        /// 只在大詞表裡的英文字。
        public var dictionaryWord = -5.0
        /// 無法解讀、原樣輸出的單一按鍵。
        public var rawKey = -5.0
        /// 原樣輸出的大寫字母：大寫不可能是注音，沒有歧義，所以代價低。
        public var rawUppercase = -1.5
        /// 原樣輸出的空白。
        public var rawSpace = -0.3
        /// 標點。
        public var punctuation = -1.0
        /// 是否修正注音打錯。
        public var typoTolerance = true
        /// 修正「按鍵順序顛倒」的代價。
        public var typoOrder = -1.5
        /// 修正「漏按聲調」的代價。
        public var typoMissingTone = -2.5
        /// 修正「按到隔壁鍵」的代價。
        public var typoNeighbor = -4.0
        /// 修正「多按一鍵」的代價。
        public var typoExtraKey = -3.0
        /// 修正「漏按介音（ㄧㄨㄩ）」的代價。
        public var typoMissingMedial = -3.0
        /// 修正「使用者自己常犯的錯」的代價。
        public var typoPersonal = -0.5
        /// 修正後組成的詞至少要這麼常見才採用。
        public var typoMinWordScore = -6.0
        /// 中英切換一次的代價。
        public var languageSwitch = -1.0
        /// 每多一個中文詞的代價：讓「再說」這種完整的詞贏過拆開的「在＋說」。
        public var chineseWord = -0.5
        /// 使用者自己打過的搭配（前一個字 → 這個詞）加分：每多一倍次數加這麼多，有上限。
        /// 讓「幫我洗」這種他常打的內容不會被詞庫的「喜」蓋掉。
        public var historyBonus = 1.0
        public var historyBonusLimit = 2.0
        /// 詞裡面相鄰兩字的用量加分上限。
        public var historyInternal = 1.0
        /// 前後字搭配分數的倍數；0 表示不看上下文。
        public var context = 1.0
        /// 同一個讀音最多拿幾個同音詞去比上下文。
        public var homophones = 4
        /// 分數比最常見的同音詞低超過這麼多的，不拿來比上下文。
        public var homophoneMargin = 3.0
        public init() {}
    }

    public let lexicon: Lexicon
    /// 使用者選過的字詞；有設定時，轉換與候選都優先採用。
    public var userPhrases: UserPhrases?
    /// 使用者送出過的詞序；有設定時，預測優先參考它。
    public var history: UserHistory?
    /// 使用者個人的打錯習慣；有設定時，他常犯的錯會直接修正。
    public var typos: UserTypos?
    /// 輸出時在中文與英文、數字之間自動加空白。只影響顯示與送出的文字，不影響分段與學習。
    public var autoSpace = false
    public let english: EnglishWords
    public var weights = Weights()
    /// 同音字依上下文挑選的規則。
    public var context = CharacterContext()

    public init(lexicon: Lexicon, english: EnglishWords = EnglishWords()) {
        self.lexicon = lexicon
        self.english = english
    }

    private struct Edge {
        let start: Int
        let end: Int
        let language: Language
        let text: String
        let score: Double
        /// 中文詞的讀音（如 ㄋㄧˇ-ㄏㄠˇ）。
        var reading: String? = nil
        /// 中文詞每個音節結束的按鍵位置（容錯後音節的按鍵不一定照標準排列，所以要另外記）。
        var syllableEnds: [Int] = []
        /// 這條邊是把打錯的按鍵修正後才成立的。
        var isCorrection = false
        /// 修正的是按鍵順序（或使用者自己更正過的打法）。
        var isReorder = false
        /// 靠使用者自己的更正紀錄、而且和旁邊的字成詞（兩個音節以上）、按鍵沒有變少的修正：
        /// 可以蓋掉本來能原樣輸出的數字或符號鍵。
        var isPersonalWord = false
        /// 原樣輸出的單一按鍵。
        var isRawKey = false
        /// 按鍵全是數字的中文詞（187 吧、54 至）。
        var isDigitOnly = false
        /// 標點邊：不改變前面的語言狀態，全形或半形等整條路徑定案後再決定。
        var punctuation: Character? = nil
    }

    /// 某個位置可以解讀成的一個音節。
    private struct SyllableOption {
        let reading: String
        let end: Int
        /// 0 表示照標準打法；負數是修正打錯的代價。
        let penalty: Double
        /// 根據使用者自己更正過的紀錄修的：證據夠強，不必再靠旁邊的字成詞。
        var isPersonal = false
        /// 個人紀錄但次數還不到門檻：要和旁邊的字成詞才採用。
        var needsWord = false
        /// 個人紀錄而且按鍵沒有變少（見 `UserTypos.mayCoverRawKeys`）。
        var keepsKeys = false
        /// 證據夠強，單字也修：順序顛倒又夾著數字或符號鍵（k27、ur8 ），英文不會這樣打；
        /// 或是使用者習慣犯這一類的錯。
        var isStrong = false
        /// 順序顛倒的修正：按鍵一個都沒少，只是換了順序。
        var isReorder = false
    }

    /// 預測只在夠有把握時才出現。量出來的命中率（2026-11-12，`wolf predictions`）：
    /// 詞庫的常見後續 11%、個人紀錄全部 46%、個人紀錄裡有把握的 75%。猜錯的提示會讓人學會不看它，所以預設只留最後一種。
    public var predictsOnlyWhenConfident = true

    private static let maxSyllablesPerWord = 8

    /// 有全形版本的標點鍵。
    static let fullWidthPunctuation: [Character: Character] = [
        ",": "，", ".": "。", "?": "？", "!": "！", ":": "：", ";": "；", "'": "、",
        "(": "（", ")": "）", "[": "「", "]": "」", "{": "『", "}": "』", "<": "，", ">": "。", "~": "～",
    ]

    /// 全形標點 → 它的按鍵（，。各有兩個鍵，取不用按 Shift 的）。
    static let punctuationKeys: [Character: Character] = Dictionary(
        uniqueKeysWithValues: fullWidthPunctuation.filter { $0.key != "<" && $0.key != ">" }.map { ($0.value, $0.key) }
    )

    private static let closingBrackets: [Character: Character] = [")": "(", "]": "[", "}": "{"]

    /// 路徑上的一小段：一個中文詞、一個英文字、一個標點或一個原樣輸出的按鍵。
    struct Piece {
        var language: Language
        let keys: Range<Int>
        var text: String
        var reading: String?
        /// 中文詞每個音節結束的按鍵位置。
        var syllableEnds: [Int] = []
        /// 無法解讀、原樣輸出的單一按鍵。
        var isRawKey = false
        /// 結尾打到一半的音節。
        var isPending = false
        /// 結尾自動換掉的聲調錯置（qu40 → 片）。
        var isToneSwap = false
        /// 自動空白：輸出時在這段後面補一個空白。不算進這段的文字，所以游標位置照字計算。
        var trailingSpace = false
    }

    public struct Candidate: Sendable, Equatable {
        public let text: String
        /// 選了這個候選後，會取代從這個按鍵位置到結尾的內容。
        public let start: Int
        /// 中文候選的讀音；切換語言的選項（照打的英文、注音符號）沒有。
        public let reading: String?
        /// 選了之後實際寫進緩衝的字元：定案文字原樣，照打的英文要用 `literal` 包起來，免得被重新轉換。
        public let inserted: String

        public init(text: String, start: Int, reading: String?, inserted: String? = nil) {
            self.text = text
            self.start = start
            self.reading = reading
            self.inserted = inserted ?? text
        }
    }

    /// 選字窗前幾個是中文候選，接著固定放「切換語言」的選項（第 8、9 個），好記。
    static let languageSwitchSlot = 7

    /// 緩衝裡「照打的英文」：ASCII 字元轉成私用區字元存放，不再被當成按鍵轉換；輸出時還原。
    public static func literal(_ character: Character) -> Character {
        guard let value = character.asciiValue else { return character }
        return Character(Unicode.Scalar(0xE000 + UInt32(value))!)
    }

    static func decodedLiteral(_ character: Character) -> Character? {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1,
              (0xE000...0xE07F).contains(scalar.value) else { return nil }
        return Character(Unicode.Scalar(UInt8(scalar.value - 0xE000)))
    }

    /// 不認英文字（強制轉成中文時用）。
    var englishEnabled = true
    /// 哪裡都可以修正打錯（強制轉成中文時用）；平常只修沒認出來的按鍵。
    var correctsAnywhere = false
    /// 選字窗裡「可能是打錯」的候選最多幾個，放在同音字前幾名之後。
    static let correctionSlots = 2
    static let correctionSlot = 5

    /// 使用者最近選的詞要有多少優勢：比詞庫第一名高這麼多。
    private static let learnedBonus = 0.3
    /// 詞庫裡的同音詞至少這麼常見，才不會被只選過一次的組合蓋掉。
    private static let commonWordScore = -5.5
    /// 選過的詞本身也在詞庫裡，而且分數和第一名差不到這麼多：兩個都常見，用選過的。
    private static let learnedMargin = 0.5

    /// 這個讀音下，使用者選過、而且該優先採用的那個字詞；沒有就是 nil。
    ///
    /// 選字紀錄大多是「前一個字＋選的字」湊成的兩字組合（叫一聲的「一聲」、開新視窗的「開新」），
    /// 只選過一次。以前一律蓋過詞庫，結果「醫生、開心、立刻、我是」全被改壞（2026-12-17，
    /// 17129 筆正確輸入裡 258 筆）。現在同音而且常見的詞庫詞還在時，要有證據才蓋：
    /// 0. 一小時內剛選的照用。
    /// 1. 使用者實際送出的內容裡，哪個用得多就用哪個（至少 2 次才算數）。
    /// 2. 沒有用量可比時，選過的詞本身也夠常見才用。
    func learnedChoice(for reading: String) -> String? {
        guard let latest = userPhrases?.texts(for: reading).first else { return nil }
        guard let top = lexicon.entries[reading]?.first, top.text != latest else { return latest }
        // 剛選的照用：正在打同一個話題，剛改過的不該馬上又被改回去。
        if userPhrases?.isFresh(reading) == true { return latest }
        guard reading.contains("-") else {
            // 單字：選過一次的「再」不該讓「貓在睡覺」變成「貓再睡覺」。他實際常用詞庫那個字時，不採用。
            let mine = history?.total(of: latest) ?? 0, theirs = history?.total(of: top.text) ?? 0
            return theirs >= UserHistory.minimumCount && theirs > mine ? nil : latest
        }
        let mine = history?.usage(of: latest) ?? 0, theirs = history?.usage(of: top.text) ?? 0
        if mine >= UserHistory.minimumCount, mine > theirs { return latest }
        if theirs >= UserHistory.minimumCount, theirs > mine { return nil }
        guard top.score >= Self.commonWordScore else { return latest }
        let known = lexicon.entries[reading]?.first { $0.text == latest }?.score
        return known.map { top.score - $0 <= Self.learnedMargin } == true ? latest : nil
    }

    /// 某個讀音的所有字詞：使用者選過的在前（最近的最優先），其餘照詞庫分數。
    func entries(for reading: String) -> [Lexicon.Entry] {
        let base = lexicon.entries[reading] ?? []
        guard let latest = userPhrases?.texts(for: reading).first else { return base }
        let top = base.first?.score ?? -.infinity
        guard learnedChoice(for: reading) != nil || reading.contains("-") else { return base }
        guard reading.contains("-") else {
            // 單字只選過一次不代表以後都要它（選過「各」之後「一個、5個」全變成「一各、5各」，2026-11-27）：
            // 排到最前面、分數和最常見的字一樣，讓前後文（一＋個）還能決定；沒有其他線索時才用選過的字。
            return [Lexicon.Entry(text: latest, score: max(top, Self.splitScore(of: reading, in: lexicon)))] + base.filter { $0.text != latest }
        }
        guard learnedChoice(for: reading) != nil else {
            // 沒被採用的仍排在第二個，選字窗裡馬上選得到。
            guard base.count >= 1, !base.contains(where: { $0.text == latest }) else { return base }
            return [base[0], Lexicon.Entry(text: latest, score: base[0].score - Self.learnedMargin)] + base.dropFirst()
        }
        // 詞庫沒有這個音的詞時，分數等於「拆成單字最好的走法」再加一點：
        // 贏過其他單字組合，但贏不過旁邊真正的詞（便利＋的 不會變成 便＋力的）。
        let score = base.isEmpty ? Self.splitScore(of: reading, in: lexicon) : top
        return [Lexicon.Entry(text: latest, score: score + Self.learnedBonus)] + base.filter { $0.text != latest }
    }

    /// 這個讀音拆成一個音節一個字、各取最常見的字時的分數總和。
    private static func splitScore(of reading: String, in lexicon: Lexicon) -> Double {
        reading.split(separator: "-").reduce(0) { $0 + (lexicon.entries[String($1)]?.first?.score ?? -8) }
    }

    /// 這串按鍵轉換後，結尾若是中文字，回傳最後一個音節的讀音與那個字。
    func lastChineseSyllable(of input: String, afterChinese: Bool) -> (reading: String, character: Character)? {
        guard let piece = pieces(Array(input), afterChinese: afterChinese, showPending: false).last,
              let reading = piece.reading?.split(separator: "-").last, let character = piece.text.last else { return nil }
        return (String(reading), character)
    }

    /// - Parameters:
    ///   - afterChinese: 這串按鍵之前的文字是不是中文；整串只有標點時用它決定全形或半形。
    ///   - showPending: 結尾還沒按聲調的音節要不要顯示成注音符號（組字區用 true，送出用 false）。
    public func segment(_ input: String, afterChinese: Bool = true, showPending: Bool = false) -> [Segment] {
        var segments: [Segment] = []
        for piece in spaced(pieces(Array(input), afterChinese: afterChinese, showPending: showPending)) {
            let text = piece.trailingSpace ? piece.text + " " : piece.text
            if let last = segments.last, last.language == piece.language {
                segments[segments.count - 1] = Segment(
                    language: piece.language,
                    keys: last.keys.lowerBound..<piece.keys.upperBound,
                    text: last.text + text
                )
            } else {
                segments.append(Segment(language: piece.language, keys: piece.keys, text: text))
            }
        }
        return segments
    }

    /// 游標前面那幾個中文字的其他選擇：先列較長的詞，再列單字。游標前不是中文時回傳空陣列。
    /// 音節邊界取自整段的轉換結果，而不是只看游標前那一截重新判斷——
    /// 否則游標在中間時，被修正過或靠後文成詞的字會被切錯。
    /// - Parameter cursor: 游標在按鍵中的位置；nil 表示結尾。
    /// - Parameter readings: 緩衝裡選定的中文字的讀音（按鍵位置 → 單一音節），讓選過的字可以再選一次。
    public func candidates(_ input: String, cursor: Int? = nil, afterChinese: Bool = true, readings: [Int: String] = [:]) -> [Candidate] {
        let keys = Array(input)
        let cursor = cursor ?? keys.count
        let all = pieces(keys, afterChinese: afterChinese, showPending: false)
        let runs = Self.runs(of: all, readings: readings)
        guard let run = runs.first(where: { $0.contains { $0.end == cursor } }),
              let last = run.firstIndex(where: { $0.end == cursor }) else {
            return toneBeforeFinal(keys, cursor: cursor, runs: runs) + switchToChinese(keys, cursor: cursor, afterChinese: afterChinese)
        }
        var result = candidates(keys, cursor: cursor, run: run, last: last)
        // 組字區現在顯示的字詞一定排第一個：選字窗的第一個和畫面上的不一樣，使用者會以為有推薦卻沒採用。
        if let shown = all.first(where: { $0.keys.upperBound == cursor && $0.reading != nil }),
           let index = result.firstIndex(where: { $0.start == shown.keys.lowerBound && $0.text == shown.text }), index > 0 {
            result.insert(result.remove(at: index), at: 0)
        }
        // 結尾的聲調錯置已經自動換掉（片）：照打的解讀（譬0、是9）排第二個，選得回來。
        if cursor == keys.count, cursor >= 2, Self.swappableFinalKeys.contains(keys[cursor - 1]), Self.isToneKey(keys[cursor - 2]),
           let piece = all.last, piece.reading != nil, weights.typoTolerance {
            var strict = self
            strict.weights.typoTolerance = false
            let raw = strict.pieces(keys, afterChinese: afterChinese, showPending: false).filter { $0.keys.lowerBound >= piece.keys.lowerBound }
            let text = raw.map(\.text).joined()
            if !text.isEmpty, !result.contains(where: { $0.text == text }) {
                // 照打的數字要鎖成原樣，不然跟在字後面又會被當成韻母換掉。
                let inserted = String(text.map { $0.isASCII ? Self.literal($0) : $0 })
                result.insert(Candidate(text: text, start: piece.keys.lowerBound, reading: nil, inserted: inserted), at: min(1, result.count))
            }
        }
        return result
    }

    /// 把整段的中文詞拆回音節，分成一串串連續的中文。
    private static func runs(of pieces: [Piece], readings: [Int: String] = [:]) -> [[(reading: String, start: Int, end: Int)]] {
        var runs: [[(reading: String, start: Int, end: Int)]] = [[]]
        for piece in pieces {
            // 選定過的字：照記下的讀音當成一個音節，和旁邊的字接成一串。
            if piece.reading == nil, piece.keys.count == 1, let reading = readings[piece.keys.lowerBound] {
                runs[runs.count - 1].append((reading, piece.keys.lowerBound, piece.keys.upperBound))
                continue
            }
            guard let reading = piece.reading else {
                runs.append([])
                continue
            }
            let starts = [piece.keys.lowerBound] + piece.syllableEnds.dropLast()
            for (syllable, (start, end)) in zip(reading.split(separator: "-"), zip(starts, piece.syllableEnds)) {
                runs[runs.count - 1].append((String(syllable), start, end))
            }
        }
        return runs
    }

    private func candidates(_ keys: [Character], cursor: Int, run: [(reading: String, start: Int, end: Int)], last: Int) -> [Candidate] {
        let syllables = run[...last].map { (reading: $0.reading, start: $0.start) }
        var result: [Candidate] = []
        var seen: Set<String> = []
        for length in stride(from: min(syllables.count, Self.maxSyllablesPerWord), through: 1, by: -1) {
            let tail = syllables.suffix(length)
            let reading = tail.map(\.reading).joined(separator: "-")
            for entry in entries(for: reading) where seen.insert(entry.text).inserted {
                result.append(Candidate(text: entry.text, start: tail.first!.start, reading: reading))
            }
        }
        // 切換語言：游標前面那個字照打的按鍵（英文），以及它的注音符號。
        let syllable = run[last]
        // 選定過的字沒有原本的按鍵，用讀音推回標準按法。
        let span = keys[syllable.start..<syllable.end]
        let typed = span.allSatisfy(\.isASCII) ? String(span) : Dachen.keys(forReading: syllable.reading)
        let switches = ([
            typed.map { Candidate(text: $0, start: syllable.start, reading: nil, inserted: String($0.map(Self.literal))) },
            Candidate(text: syllable.reading, start: syllable.start, reading: nil),
        ] as [Candidate?]).compactMap { $0 }.filter { seen.insert($0.text).inserted }
        // 可能是打錯：這個字的按鍵照容錯規則修正後的讀音（vu.3 朽 → u.3 有）。打對的字不會自動改，改由這裡選。
        var corrections: [Candidate] = []
        if weights.typoTolerance {
            // 這個字是一串中文的開頭時，也從前面一兩個沒認成中文的鍵開始試（5ek4 多按 e：從 5 開始修成「這」）。
            var starts = [syllable.start]
            if last == 0 {
                for back in 1...2 where syllable.start - back >= 0 && keys[syllable.start - back].isASCII && keys[syllable.start - back] != " " {
                    starts.append(syllable.start - back)
                }
            }
            // 所有起點的修正一起比，代價小的（比較可能的打錯）排前面。
            let options = starts.flatMap { start in
                syllableOptions(in: keys, from: start).filter { $0.penalty < 0 && $0.end == syllable.end }.map { (start, $0) }
            }.sorted { $0.1.penalty > $1.1.penalty }
            for (start, option) in options {
                guard let entry = entries(for: option.reading).first, seen.insert(entry.text).inserted else { continue }
                corrections.append(Candidate(text: entry.text, start: start, reading: option.reading))
                if corrections.count == Self.correctionSlots { break }
            }
        }
        result.insert(contentsOf: corrections, at: min(result.count, Self.correctionSlot))
        result.insert(contentsOf: switches, at: min(result.count, Self.languageSwitchSlot))
        return result
    }

    /// 同音字的分數差不到這麼多（log10），就算「沒把握」：選錯的機會不小。
    /// 1.0 會算進 在／再、他／她、作／做、以／已、是／事；不會算進 我、你、好 這類幾乎沒有對手的字。
    static let doubtfulMargin = 1.0

    /// 輸入法沒把握的地方（按鍵位置，由左到右）：按 ↑ 會直接跳過去開選字窗。
    /// - 有分數相近的同音字詞（在／再、我在／我再）。同音的寫法只有一種、或第二名差很遠的不算。
    /// - 沒認出來的按鍵（多半是打錯）。
    /// - Parameter fixed: 使用者已經選定的字的位置，不再列為可疑。
    public func doubtfulStops(_ input: String, afterChinese: Bool = true, fixed: Set<Int> = []) -> [Int] {
        let keys = Array(input)
        let all = pieces(keys, afterChinese: afterChinese, showPending: false)
        var result: [Int] = []
        for (index, piece) in all.enumerated() {
            if let reading = piece.reading {
                guard !fixed.contains(piece.keys.lowerBound) else { continue }
                let same = entries(for: reading)
                if same.count >= 2, same[0].score - same[1].score < Self.doubtfulMargin { result.append(piece.keys.upperBound) }
            } else if piece.isRawKey, keys[piece.keys.lowerBound].isASCIILetter {
                // 一串沒認出來的按鍵只停在最後面。
                let next = index + 1 < all.count ? all[index + 1] : nil
                if !(next?.isRawKey == true && keys[next!.keys.lowerBound].isASCIILetter) { result.append(piece.keys.upperBound) }
            }
        }
        return result
    }

    /// 游標前面是英文或沒認出來的按鍵：提供強制轉成中文、以及注音符號本身。
    /// 不是字母、單獨不成音的韻母鍵（ㄚㄞㄢㄦㄤㄝㄡㄥ）。
    private static let finalKeys: Set<Character> = ["8", "9", "0", "-", ";", ",", ".", "/"]

    /// 聲調鍵按在最後一個韻母鍵前面（qu40 想打 qu04「片」）：照打是「譬0」，打對的不自動改，
    /// 所以游標停在那個單獨的韻母鍵後面按 ↓ 時，把順序更正後的字詞排在最前面（影片、片）。
    private func toneBeforeFinal(_ keys: [Character], cursor: Int, runs: [[(reading: String, start: Int, end: Int)]]) -> [Candidate] {
        guard weights.typoTolerance, cursor >= 2, cursor <= keys.count, Self.finalKeys.contains(keys[cursor - 1]),
              Self.isToneKey(keys[cursor - 2]),
              let run = runs.first(where: { $0.last?.end == cursor - 1 }), let previous = run.last else { return [] }
        var result: [Candidate] = []
        var seen: Set<String> = []
        for option in syllableOptions(in: keys, from: previous.start) where (option.isReorder || option.isPersonal) && option.end == cursor {
            // 和前面的字成詞的（影片）先列，再列單字（片）。
            let before = run.dropLast()
            for length in stride(from: min(before.count, Self.maxSyllablesPerWord - 1), through: 0, by: -1) {
                let tail = before.suffix(length)
                let reading = (tail.map(\.reading) + [option.reading]).joined(separator: "-")
                let start = tail.first?.start ?? previous.start
                for entry in entries(for: reading).prefix(length == 0 ? 3 : 1) where seen.insert(entry.text).inserted {
                    result.append(Candidate(text: entry.text, start: start, reading: reading))
                }
            }
        }
        return result
    }

    private func switchToChinese(_ keys: [Character], cursor: Int, afterChinese: Bool) -> [Candidate] {
        // 游標前面連續的非中文按鍵（英文字、沒認出來的按鍵），往前到中文、定案文字或空白為止。
        let all = pieces(keys, afterChinese: afterChinese, showPending: false)
        guard let end = all.lastIndex(where: { $0.keys.upperBound == cursor }) else { return [] }
        var start = cursor
        // 之前手動切成英文的（私用區字元）也算，讓它可以再切回中文。
        // 選成全形的標點（『）也算，推回它的按鍵，讓它可以再改成半形。
        func typedKey(_ index: Int) -> Character? {
            let key = Self.decodedLiteral(keys[index]) ?? Self.punctuationKeys[keys[index]] ?? keys[index]
            // 空白只有在最後面時算進來（一聲）：up␠ 切成英文後還能切回「因」。
            return key.isASCII && (key != " " || index == cursor - 1) ? key : nil
        }
        for piece in all[...end].reversed() {
            guard piece.reading == nil, piece.keys.allSatisfy({ typedKey($0) != nil }) else { break }
            start = piece.keys.lowerBound
        }
        guard start < cursor else { return [] }
        let span = keys[start..<cursor].map { Self.decodedLiteral($0) ?? Self.punctuationKeys[$0] ?? $0 }[...]
        var result: [Candidate] = []
        // 最後一個音節還沒打聲調（漏按，或使用者打到一半）：各聲調的字依常見程度一起列出來，選一個就補上聲調。
        // 空白當一聲的也算在內。使用者常漏按聲調（2026-11-18 的打錯紀錄裡，漏掉的鍵最多是聲調），所以放在最前面。
        if weights.typoTolerance, span.count <= 3, let symbols = Dachen.symbols(for: span) {
            let toned = Dachen.tones.values.flatMap { mark in
                entries(for: symbols + mark).prefix(2).map { (entry: $0, reading: symbols + mark) }
            }.sorted { $0.entry.score > $1.entry.score }
            for item in toned.prefix(Self.correctionSlots + 5) where !result.contains(where: { $0.text == item.entry.text }) {
                result.append(Candidate(text: item.entry.text, start: start, reading: item.reading))
            }
        }
        var chinese = self
        chinese.englishEnabled = false
        chinese.correctsAnywhere = true
        let forcedPieces = chinese.pieces(Array(span), afterChinese: afterChinese, showPending: false)
        let forced = forcedPieces.map(\.text).joined()
        if forced.contains(where: { !$0.isASCII && $0.isLetter }) {
            // 整段都轉成中文時帶上讀音，選了之後還能再選字。
            // 當成聲調的空白可能自成一段，不算在內。
            let words = forcedPieces.filter { $0.text != " " && !$0.text.isEmpty }
            let readings = words.compactMap(\.reading)
            let reading = readings.count == words.count ? readings.joined(separator: "-") : nil
            result.append(Candidate(text: forced, start: start, reading: reading))
            // 整段是一個字或一個詞時，同音的也一起列：104 被當成數字，想打的是「伴」不是「辦」，
            // 不必先切成中文再開一次選字窗（使用者 2026-11-11：伴獸家家酒）。
            if words.count == 1, let reading {
                for entry in entries(for: reading) where entry.text != forced {
                    result.append(Candidate(text: entry.text, start: start, reading: reading))
                }
            }
        }
        // 其他可能的打錯：整段當成一個音節，照容錯規則修正出的其他讀音（最像的在前），各列最常見的那個字。
        if weights.typoTolerance {
            let spanKeys = Array(span)
            // 結尾的空白可能是聲調，也可能只是分隔，兩種都算「整段」。
            let ends = spanKeys.last == " " ? [spanKeys.count, spanKeys.count - 1] : [spanKeys.count]
            let options = chinese.syllableOptions(in: spanKeys, from: 0)
                .filter { $0.penalty < 0 && ends.contains($0.end) }.sorted { $0.penalty > $1.penalty }
            // 最像的那個讀音多列幾個同音字（uvp␠ → 心、新、欣），其餘讀音各列一個。
            for (index, option) in options.prefix(Self.correctionSlots + 1).enumerated() {
                for entry in entries(for: option.reading).prefix(index == 0 ? 4 : 1)
                where !result.contains(where: { $0.text == entry.text }) {
                    result.append(Candidate(text: entry.text, start: start, reading: option.reading))
                }
            }
        }
        if let symbols = Dachen.symbolsByKey(span) {
            result.append(Candidate(text: symbols, start: start, reading: nil))
        }
        // 照打：畫面上被換掉的（[] 變成「」、. 變成。）可以改回按的那個字元。
        let typed = String(span)
        let shown = all.filter { $0.keys.lowerBound >= start && $0.keys.upperBound <= cursor }.map(\.text).joined()
        if shown != typed, !result.contains(where: { $0.text == typed }) {
            result.append(Candidate(text: typed, start: start, reading: nil, inserted: String(typed.map(Self.literal))))
        }
        // 反過來：整段都是標點、畫面上是半形（手動改過，或在英文語境）時，可以改成全形。
        // 只看結尾那幾個標點（hello[ 只改 [）。
        let marks = span.reversed().prefix { Self.fullWidthPunctuation[$0] != nil }.reversed()
        let fullWidth = String(marks.compactMap { Self.fullWidthPunctuation[$0] })
        let marksStart = cursor - marks.count
        let marksShown = all.filter { $0.keys.lowerBound >= marksStart && $0.keys.upperBound <= cursor }.map(\.text).joined()
        if !marks.isEmpty, marksShown != fullWidth, !result.contains(where: { $0.text == fullWidth }) {
            result.append(Candidate(text: fullWidth, start: marksStart, reading: nil))
        }
        return result
    }

    /// 開啟自動空白時，在「中文字 ↔ 英文字母或數字」相鄰的地方，於前一段結尾補一個空白。
    /// 標點、空白旁邊不補；已經有空白的不重複補。
    private func spaced(_ pieces: [Piece]) -> [Piece] {
        guard autoSpace, pieces.count >= 2 else { return pieces }
        func isHan(_ character: Character?) -> Bool {
            character.map { !$0.isASCII && $0.isLetter } ?? false
        }
        func isLatin(_ character: Character?) -> Bool {
            character.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false
        }
        var result = pieces
        for index in result.indices.dropLast() {
            let before = result[index].text.last
            let after = result[index + 1].text.first
            if (isHan(before) && isLatin(after)) || (isLatin(before) && isHan(after)) {
                result[index].trailingSpace = true
            }
        }
        return result
    }

    /// 把轉換結果拆成一個個詞（給用詞紀錄用）：中文詞、英文字各算一個；標點與空白把句子切開。
    public func sentences(_ input: String, afterChinese: Bool = true) -> [[String]] {
        var result: [[String]] = [[]]
        var literal = ""
        func flushLiteral() {
            if !literal.isEmpty { result[result.count - 1].append(literal) }
            literal = ""
        }
        let keys = Array(input)
        for piece in pieces(keys, afterChinese: afterChinese, showPending: false) {
            let isLiteral = piece.keys.count == 1 && !keys[piece.keys.lowerBound].isASCII
            let isWord = piece.reading != nil || (piece.language == .english && !piece.isRawKey && piece.text.allSatisfy(\.isLetter))
            if isLiteral, piece.text.allSatisfy({ $0.isLetter }) {
                // 從選字窗或預測選進來的字是一個一個存的，相連的併成一個詞。
                literal += piece.text
            } else if isWord {
                flushLiteral()
                result[result.count - 1].append(piece.text)
            } else {
                flushLiteral()
                if piece.text != " " { result.append([]) }
            }
        }
        flushLiteral()
        return result.filter { !$0.isEmpty }
    }

    /// 預測接下來的內容，最可能的在前，最多 9 個。結尾必須是完整的詞（不是打到一半的音節、標點或空白）。
    /// 使用者自己的用詞紀錄排前面；結尾是中文時再補上詞庫裡以它開頭的常見詞。
    public func predictions(_ input: String, afterChinese: Bool = true) -> [String] {
        guard let words = wordsBeforePrediction(input, afterChinese: afterChinese) else { return [] }
        return predictions(afterWords: words)
    }

    /// 這串按鍵的結尾能不能接預測：必須是完整的詞（不是打到一半的音節、沒認出來的按鍵、標點或空白）。
    public func canPredict(after input: String, afterChinese: Bool = true) -> Bool {
        wordsBeforePrediction(input, afterChinese: afterChinese) != nil
    }

    private func wordsBeforePrediction(_ input: String, afterChinese: Bool) -> [String]? {
        let keys = Array(input)
        let all = pieces(keys, afterChinese: afterChinese, showPending: true)
        guard let last = all.last, !last.isPending, !last.isRawKey, last.text != " ",
              let words = sentences(input, afterChinese: afterChinese).last, let lastWord = words.last,
              last.text.last == lastWord.last else { return nil }
        return words
    }

    /// 送出之後、組字區是空的時候預測接下來的內容：剛送出的結尾是句末標點就預測下一句的開頭，
    /// 是中文字或英文字就預測它的後續；其他情況（逗號、空白、數字…）不預測。
    public func predictions(following committed: String) -> [String] {
        guard let last = committed.last else { return [] }
        if "。？！?!".contains(last) {
            let likely = history?.likely(after: [UserHistory.sentenceStart]) ?? []
            guard predictsOnlyWhenConfident else { return Array(likely.prefix(9)) }
            guard let top = history?.confident(after: UserHistory.sentenceStart) else { return [] }
            return Array(([top] + likely.filter { $0 != top }).prefix(9))
        }
        let words: [String]
        if last.isASCII {
            let word = String(committed.reversed().prefix { $0.isASCII && $0.isLetter }.reversed())
            words = word.isEmpty ? [] : [word]
        } else {
            words = committed.reversed().prefix { !$0.isASCII && $0.isLetter }.reversed().map(String.init)
        }
        return words.isEmpty ? [] : predictions(afterWords: words)
    }

    /// 前文（照順序的詞）之後最可能接什麼。
    /// 只有個人紀錄夠有把握時才預測（寧缺勿濫）；有把握的排第一，其餘的（較少用的搭配、詞庫的常見詞）
    /// 只在使用者按 Tab 展開時當成其他選項。
    private func predictions(afterWords words: [String]) -> [String] {
        var result = history?.likely(after: words) ?? []
        if predictsOnlyWhenConfident {
            guard let top = history?.confident(afterWords: words) else { return [] }
            result = [top] + result.filter { $0 != top }
        }

        // 結尾連續的中文字：較長的前文比較準，排前面。
        var tail = ""
        for word in words.reversed() {
            guard !word.allSatisfy(\.isASCII) else { break }
            tail = word + tail
        }
        for length in stride(from: min(tail.count, 6), through: 2, by: -1) {
            for rest in lexicon.continuations[String(tail.suffix(length))] ?? [] where !result.contains(rest) {
                result.append(rest)
            }
        }
        return Array(result.prefix(9))
    }

    /// 組字區要顯示的文字，以及游標可以停的位置（按鍵位置 ↔ 文字位置）。
    /// 中文一個字停一次、英文一個字母停一次，不會停在一個字的按鍵中間。
    public func layout(_ input: String, afterChinese: Bool = true) -> (text: String, stops: [(key: Int, offset: Int)]) {
        let keys = Array(input)
        var text = ""
        var stops = [(key: 0, offset: 0)]
        for piece in spaced(pieces(keys, afterChinese: afterChinese, showPending: true)) {
            let base = text.count
            text += piece.text
            if piece.reading != nil, piece.syllableEnds.count == piece.text.count {
                for (index, end) in piece.syllableEnds.enumerated() { stops.append((end, base + index + 1)) }
            } else if piece.language == .english, piece.keys.count == piece.text.count {
                for index in 1...piece.text.count { stops.append((piece.keys.lowerBound + index, base + index)) }
            }
            if stops.last?.key != piece.keys.upperBound { stops.append((piece.keys.upperBound, text.count)) }
            // 補上的空白不是可以停的位置。
            if piece.trailingSpace { text += " " }
        }
        return (text, stops)
    }

    /// 游標前面那個單位（一個中文字、一個英文字母…）從哪個按鍵開始。用整段的版面判斷，給中間編輯用。
    public func unitStart(_ input: String, before cursor: Int, afterChinese: Bool = true) -> Int {
        layout(input, afterChinese: afterChinese).stops.last { $0.key < cursor }?.key ?? 0
    }

    /// 按一次退格該刪掉結尾幾個按鍵。以「畫面上的一個單位」為準：
    /// - 打到一半的音節：一個注音符號。
    /// - 已完成的中文字：整個字（含聲調）。
    /// - 被判成英文、但其實沒認出來的一段（多半是注音打錯：uv、us3、q3w）：整段一次刪掉，
    ///   不必一個字母一個字母退（使用者 2026-11-10 再次確認）。「一段」是結尾連在一起、沒有空白的英數字。
    /// - 例外，一次刪一個字元：詞表認得的英文字或常用字的開頭（hello、hel）、純數字（1234）、
    ///   含大寫字母的（OpenAI、Costco：大寫不可能是注音，是真的在打英文）、標點、空白。
    public func backspaceLength(_ input: String, afterChinese: Bool = true) -> Int {
        let keys = Array(input)
        let all = pieces(keys, afterChinese: afterChinese, showPending: true)
        guard let last = all.last else { return 0 }
        if last.isPending { return 1 }
        if last.reading != nil {
            let lastSyllableStart = last.syllableEnds.dropLast().last ?? last.keys.lowerBound
            return keys.count - lastSyllableStart
        }
        func isAlphanumeric(_ piece: Piece) -> Bool {
            piece.reading == nil && !piece.isPending
                && piece.keys.allSatisfy { keys[$0].isASCII && (keys[$0].isLetter || keys[$0].isNumber) }
        }
        let token = all.reversed().prefix(while: isAlphanumeric)
        guard token.contains(where: \.isRawKey) else { return 1 }
        let characters = token.reversed().flatMap { $0.keys.map { keys[$0] } }
        if characters.allSatisfy(\.isNumber) || characters.contains(where: \.isUppercase) { return 1 }
        // 英文字刪到一半（hello → hel）：還是某個常用字的開頭，繼續一次刪一個字母。
        if characters.allSatisfy(\.isLetter), english.isWordOrPrefix(String(characters)) { return 1 }
        return characters.count
    }

    func pieces(_ keys: [Character], afterChinese: Bool, showPending: Bool) -> [Piece] {
        guard !keys.isEmpty else { return [] }
        // 結尾的韻母鍵也會被當成打到一半的音節（ㄢ）；能換成聲調錯置的更正時，組字區和送出一樣顯示更正後的字。
        if showPending, keys.count >= 2, Dachen.rimes[keys[keys.count - 1]] != nil, Self.isToneKey(keys[keys.count - 2]) {
            let swapped = swappingTrailingTone(keys, resolve(bestPath(keys), afterChinese: afterChinese))
            if let last = swapped.last, last.isToneSwap { return swapped }
            // 有順序顛倒的習慣時，整段轉換本身就把韻母鍵併進前一個字（qu40 → 片），也照那樣顯示。
            if let last = swapped.last, last.reading != nil, last.syllableEnds.last == keys.count,
               keys.count - (last.syllableEnds.dropLast().last ?? last.keys.lowerBound) >= 2 { return swapped }
        }
        if showPending, let pending = pendingSyllable(in: keys) {
            // 結尾是打到一半的音節：前面的部分單獨轉換（不讓還沒打完的按鍵影響前面的判斷），結尾顯示注音符號。
            var result = swappingToneBeforePunctuation(keys, resolve(pending.head, afterChinese: afterChinese))
            result.append(Piece(language: .chinese, keys: pending.start..<keys.count, text: pending.symbols, isPending: true))
            return result
        }
        if !showPending, let completed = completingTrailingSyllable(keys, afterChinese: afterChinese) {
            return swappingToneBeforePunctuation(keys, completed)
        }
        return swappingToneBeforePunctuation(keys, swappingTrailingTone(keys, resolve(bestPath(keys), afterChinese: afterChinese)))
    }

    /// 結尾的韻母鍵（數字 8 9 0 -、/）緊接在聲調後面、本身沒成字時，多半是聲調按早了（qu40 想打「片」）：
    /// 直接換成更正的字詞，照打的解讀（譬0）放在選字窗第二個。使用者 2026-11-26 要求：明明有推薦就直接換上。
    /// 句中的由 bestPath 處理（落單的韻母數字算沒認出來的鍵）。逗號、句號、分號是標點，見 swappingToneBeforePunctuation。
    private static let swappableFinalKeys: Set<Character> = ["8", "9", "0", "-", "/"]

    /// 常接在數字後面的字：前面的數字是真的數字，不當成按早的韻母。
    private static let numberUnits: Set<Character> = Set("點個歲號年月日元塊次分秒天位件本張台樓層週周倍成折人隻條")

    /// 聲調鍵，空白（一聲）也算。
    private static func isToneKey(_ key: Character) -> Bool { "3467 ".contains(key) }

    /// 也是韻母的標點鍵（ㄝ ㄡ ㄤ）。
    private static let punctuationFinalKeys: Set<Character> = [",", ".", ";"]

    /// 聲調按在 ㄝ ㄡ ㄤ 前面（yj/3ru6, 想打「總結」）：這三個鍵同時是逗號、句號、分號，「字＋標點」極常見，
    /// 所以只有在「和前面的字成詞（總結），而且照打的字不成詞（總集）」時才換；單字的放在選字窗第一個。
    private func swappingToneBeforePunctuation(_ keys: [Character], _ pieces: [Piece]) -> [Piece] {
        guard weights.typoTolerance, !correctsAnywhere else { return pieces }
        var result = pieces
        var index = 1
        while index < result.count {
            defer { index += 1 }
            let mark = result[index]
            let key = mark.keys.lowerBound
            guard mark.keys.count == 1, mark.reading == nil, Self.punctuationFinalKeys.contains(keys[key]),
                  key >= 2, Self.isToneKey(keys[key - 1]),
                  result[index - 1].reading != nil, result[index - 1].keys.upperBound == key,
                  let run = Self.runs(of: Array(result[..<index])).last, let previous = run.last, run.count >= 2 else { continue }
            let before = run.dropLast()
            search: for option in syllableOptions(in: keys, from: previous.start)
            where (option.isReorder || option.isPersonal) && option.end == key + 1 {
                for length in stride(from: min(before.count, Self.maxSyllablesPerWord - 1), through: 1, by: -1) {
                    let tail = before.suffix(length)
                    let prefix = tail.map(\.reading)
                    guard let start = tail.first?.start, let first = result.firstIndex(where: { $0.keys.lowerBound == start }),
                          entries(for: (prefix + [previous.reading]).joined(separator: "-")).isEmpty,
                          let entry = entries(for: (prefix + [option.reading]).joined(separator: "-")).first,
                          entry.score >= weights.typoMinWordScore else { continue }
                    let piece = Piece(language: .chinese, keys: start..<key + 1, text: entry.text,
                                      reading: (prefix + [option.reading]).joined(separator: "-"),
                                      syllableEnds: tail.map(\.end) + [key + 1])
                    result.replaceSubrange(first...index, with: [piece])
                    index = first
                    break search
                }
            }
        }
        return result
    }

    /// 送出時結尾是沒打聲調的音節、而且裡面有標點鍵當韻母（ru, 想打「接」）：英文不會這樣打，
    /// 換成最常見的那個聲調的字，不要送出「ru,」。全是字母的（rm、cp）和夾數字的（v8）照打。
    private func completingTrailingSyllable(_ keys: [Character], afterChinese: Bool) -> [Piece]? {
        guard weights.typoTolerance, !correctsAnywhere, let pending = pendingSyllable(in: keys), keys.count - pending.start >= 2,
              keys[pending.start...].contains(where: { Self.punctuationFinalKeys.contains($0) || $0 == "/" }) else { return nil }
        let toned = Dachen.tones.values.compactMap { mark in entries(for: pending.symbols + mark).first.map { (entry: $0, reading: pending.symbols + mark) } }
        guard let best = toned.max(by: { ($0.entry.score, $1.reading) < ($1.entry.score, $0.reading) }) else { return nil }
        return resolve(pending.head, afterChinese: afterChinese)
            + [Piece(language: .chinese, keys: pending.start..<keys.count, text: best.entry.text, reading: best.reading, syllableEnds: [keys.count])]
    }

    private func swappingTrailingTone(_ keys: [Character], _ result: [Piece]) -> [Piece] {
        guard weights.typoTolerance, !correctsAnywhere, let lastKey = keys.last, Self.swappableFinalKeys.contains(lastKey),
              let tail = result.last, tail.keys == keys.count - 1..<keys.count else { return result }
        // 結尾那個鍵可能原樣輸出（0），也可能被當成漏打聲調的音節（ㄢ，有漏打聲調習慣時）；兩種都換。
        let runs = Self.runs(of: Array(result.dropLast()) + [Piece(language: .english, keys: tail.keys, text: "", isRawKey: true)])
        let syllables = runs.flatMap { $0 }
        for candidate in toneBeforeFinal(keys, cursor: keys.count, runs: runs) {
            guard let reading = candidate.reading,
                  let index = result.firstIndex(where: { $0.keys.lowerBound == candidate.start }) else { continue }
            let ends = syllables.filter { $0.start >= candidate.start && $0.end < keys.count - 1 }.map(\.end) + [keys.count]
            guard ends.count == reading.split(separator: "-").count else { continue }
            return Array(result[..<index]) + [Piece(language: .chinese, keys: candidate.start..<keys.count, text: candidate.text,
                                                    reading: reading, syllableEnds: ends, isToneSwap: true)]
        }
        return result
    }

    /// 整串按鍵分數最高的解讀。
    /// 整串按鍵分數最高的解讀。打得出正確注音的照打，不自動修正（使用者 2026-11-10 定案）：
    /// 先不修正地轉換一次，只有轉換後剩下「沒認出來的字母鍵」時，才允許修正，而且修正必須蓋到那些鍵。
    /// 其他可能的修正放在選字窗裡（`candidates`）。
    private func bestPath(_ keys: [Character]) -> [Edge] {
        guard !keys.isEmpty else { return [] }
        guard weights.typoTolerance else { return bestPath(keys, unexplained: []) }
        if correctsAnywhere { return bestPath(keys, unexplained: Set(keys.indices)) }
        var strict = self
        strict.weights.typoTolerance = false
        let path = strict.bestPath(keys, unexplained: [])
        // 沒認出來的：落單的字母鍵，以及緊接在字母後面、落單的聲調數字（us3 的 3：英文字後面不會直接接 3）。
        // 轉出來是單獨的注音符號（e␠ → ㄍ）也算：詞庫收了這些符號，但幾乎都是打錯（;e␠ 是 e;␠ 按反了）。
        let unexplained = Set(path.filter { edge in
            if edge.reading != nil, UserHistory.hasBopomofo(edge.text) { return true }
            // 原樣輸出的數字或符號鍵，但它開頭的那幾個鍵是使用者重複更正過的順序顛倒（9y4 想打「在」，不是「9字」）。
            if edge.isRawKey || edge.punctuation != nil, let typos, (2...5).contains(where: { length in
                edge.start + length <= keys.count && typos.isConfirmedReorder(String(keys[edge.start..<edge.start + length]))
            }) { return true }
            guard edge.isRawKey else { return false }
            let key = keys[edge.start]
            return key.isASCIILetter || ("3467".contains(key) && edge.start > 0 && keys[edge.start - 1].isASCIILetter)
        }.map(\.start))
        // 中文字的聲調後面落單的韻母數字（qu40 的 0）：多半是聲調按早了。只能併回前一個字（順序顛倒），
        // 不可以被當成多按的鍵刪掉（他 8算 的 8 是真的數字）。
        let strayRimes = Set(path.filter { edge in
            guard edge.isRawKey else { return false }
            let key = keys[edge.start]
            return Self.swappableFinalKeys.contains(key) && edge.start >= 2 && Self.isToneKey(keys[edge.start - 1])
                && path.contains { $0.end == edge.start && $0.reading != nil }
                // 後面接數字或單位（是9點、第8個、890）時是在打數字。
                && !(edge.end < keys.count && keys[edge.end].isASCIIDigit)
                && !path.contains { $0.start == edge.end && $0.text.first.map(Self.numberUnits.contains) == true }
        }.map(\.start))
        // 原樣輸出的數字或符號鍵，但從它開始的幾個鍵是使用者更正過的打錯：成詞的個人修正可以蓋它（主014 → 主辦）。
        let rawStarts = Set(path.filter { $0.isRawKey || $0.punctuation != nil }.map(\.start))
        let personalRaw: Set<Int> = typos.map { typos in
            Set(path.filter { edge in
                // 開頭剛好是很短的英文字（a、us、jig）也一樣：a9␠ 想打「拍」，照打是「a哀」，沒有落單的鍵，
                // 所以不會進修正流程。更正過的那串按鍵要比英文字長（連到後面的鍵），才是在打注音。
                let isShortEnglish = edge.language == .english && !edge.isRawKey && edge.end - edge.start <= 3
                // 開頭是打對的中文字、後面多出一個落單的鍵也一樣（2u33 想打「點」，照打是「底3」）：
                // 更正過的那串按鍵要蓋到那個落單的鍵。
                let isChinese = edge.reading != nil && edge.punctuation == nil
                let isRaw = (edge.isRawKey || edge.punctuation != nil) && !keys[edge.start].isASCIILetter
                guard isShortEnglish || isChinese || isRaw else { return false }
                return (2...5).contains { length in
                    let end = edge.start + length
                    guard !isShortEnglish || end > edge.end else { return false }
                    guard !isChinese || (end > edge.end && end <= keys.count && (edge.end..<end).contains(where: rawStarts.contains)) else { return false }
                    guard end <= keys.count, typos.mayCoverRawKeys(String(keys[edge.start..<end])) else { return false }
                    // 開頭多按的數字：前面緊接著照打的數字時是在打數字（112.␠ 的 1），不修。
                    // 要看前一個鍵是不是「原樣輸出」的數字；前一個字的聲調鍵也是數字鍵（得 2k6 的 6），那不算。
                    if typos.dropsLeadingDigit(String(keys[edge.start..<end])), edge.start > 0,
                       keys[edge.start - 1].isASCIIDigit, rawStarts.contains(edge.start - 1) { return false }
                    // 全是數字、後面又接數字或單位（有40個、第13號）時是在打數字。
                    guard keys[edge.start..<end].allSatisfy(\.isASCIIDigit) else { return true }
                    return !(end < keys.count && keys[end].isASCIIDigit)
                        && !path.contains { $0.start == end && $0.text.first.map(Self.numberUnits.contains) == true }
                }
            }.map(\.start))
        } ?? []
        return unexplained.isEmpty && strayRimes.isEmpty && personalRaw.isEmpty
            ? path : bestPath(keys, unexplained: unexplained, strayRimes: strayRimes, personalRaw: personalRaw)
    }

    /// - Parameter unexplained: 不修正時沒認出來的字母鍵位置；修正的邊必須至少蓋到其中一個。
    /// - Parameter strayRimes: 聲調後面落單的韻母數字；只有順序顛倒的修正可以蓋。
    /// - Parameter personalRaw: 原樣輸出的數字或符號鍵、但開頭是使用者更正過的打錯；只有成詞的個人修正可以蓋。
    private func bestPath(_ keys: [Character], unexplained: Set<Int>, strayRimes: Set<Int> = [], personalRaw: Set<Int> = []) -> [Edge] {
        // 狀態＝（最後一條邊的語言, 最後一個字）。記最後一個字是為了算前後字搭配：
        // 「明天」後面接「再」或「在」，分數不同。每個位置只有幾條邊結束，狀態數量很小。
        struct State: Hashable {
            let language: Language
            let last: Character
            /// 最後一個字的前一個字（查使用者的用詞紀錄要看前兩個字）；不是連續的中文時是句子開頭的標記。
            var before: Character = CharacterContext.sentenceStart
        }
        typealias Entry = (score: Double, edge: Edge?, previous: State?)
        let context = self.context
        let contextWeight = weights.context
        func contextScore(_ previous: Character, _ next: Character) -> Double {
            contextWeight == 0 ? 0 : contextWeight * context.score(previous, next)
        }
        /// 走過這條邊之後，下一個字看到的「前一個字」。
        func lastCharacter(after edge: Edge) -> Character {
            if edge.punctuation != nil { return CharacterContext.sentenceStart }
            guard let last = edge.text.last else { return CharacterContext.sentenceStart }
            if edge.language == .chinese { return last }
            if last.isNumber { return CharacterContext.afterNumber }
            if last.isLetter { return CharacterContext.afterLatin }
            return CharacterContext.sentenceStart
        }
        var best = Array(repeating: [State: Entry](), count: keys.count + 1)
        for language in [Language.chinese, .english] {
            best[0][State(language: language, last: CharacterContext.sentenceStart)] = (0, nil, nil)
        }

        // 每個位置可以解讀成哪些音節，同一次轉換裡會被不同起點的詞重複問到，算一次就好。
        var options = [[SyllableOption]?](repeating: nil, count: keys.count + 1)
        // 同分時要有固定的勝負：字典的走訪順序每次不一定相同，會讓組字區顯示的和送出的選到不同的同音字。
        // 所以狀態一律照固定順序走訪，同分時先到的贏。
        func ordered(_ states: [State: Entry]) -> [(key: State, value: Entry)] {
            states.sorted {
                ($0.key.language == .chinese ? 0 : 1, String($0.key.last), String($0.key.before))
                    < ($1.key.language == .chinese ? 0 : 1, String($1.key.last), String($1.key.before))
            }
        }
        for position in 0..<keys.count where !best[position].isEmpty {
            let states = ordered(best[position])
            for edge in edges(in: keys, from: position, options: &options) {
                for (state, entry) in states {
                    // 修正打錯的邊只能出現在中文語境：開頭、中文後面，或空白與標點後面。
                    // 緊接在英數字後面的不修，避免把英文字的後半段改成中文。
                    if edge.isCorrection, position > 0, state.language == .english,
                       keys[position - 1].isLetter || keys[position - 1].isNumber { continue }
                    // 全是數字鍵的字緊接在數字後面時是在打數字（電話、編號、sha256），不轉成中文。
                    // 只看「原樣輸出的數字鍵」：前一個中文字的聲調（影片 qu04 後面的 187）和認得的英文字（mp4）都不算。
                    if edge.isDigitOnly, let previous = entry.edge, previous.isRawKey, previous.text.last?.isNumber == true { continue }
                    // 修正只能用在沒認出來的按鍵上，不可以蓋掉本來就打得對的內容。
                    if edge.isCorrection, !(edge.start..<edge.end).contains(where: unexplained.contains),
                       !(edge.isReorder && (edge.start..<edge.end).contains(where: strayRimes.contains)),
                       !(edge.isPersonalWord && (edge.start..<edge.end).contains(where: personalRaw.contains)) { continue }
                    // 標點邊維持前一個語言狀態，不算切換。
                    if edge.punctuation != nil, state.language != edge.language { continue }
                    let switched = position > 0 && state.language != edge.language
                    var score = entry.score + edge.score + (switched ? weights.languageSwitch : 0)
                    if edge.language == .chinese, edge.punctuation == nil, let first = edge.text.first {
                        score += contextScore(state.last, first)
                        // 前一個是中文字或句子開頭時，查使用者自己打過幾次這個搭配。
                        // 句首的紀錄只用在真正的句首：整段的開頭，或中文後面的標點之後。
                        // 空白、或數字英文後面的標點之後不算，否則常在句首打的字（你、我）會拿到很高的加分，
                        // 讓「codex 1；␠你」贏過打得正確的「codex 幫你」（1; ＝ㄅㄤ）。
                        let isSentenceStart = state.last == CharacterContext.sentenceStart && (entry.edge == nil
                            || (entry.edge?.punctuation != nil && entry.previous.map { !$0.last.isASCII } == true))
                        // 句首只認兩個字以上的詞：句首的單字紀錄（可、那、這、的）次數都很大，
                        // 會讓「可惜、那裡、的話」在組字區開頭被拆成「可＋習、那＋理、的＋化」。
                        if let history, edge.reading != nil, !state.last.isASCII || (isSentenceStart && edge.text.count >= 2) {
                            // 前兩個字的紀錄比較準；前一個字的紀錄可能因為後續太多被擠掉。
                            var count = history.count(after: String(state.last), next: edge.text)
                            if !state.before.isASCII, !state.last.isASCII {
                                count = max(count, history.count(after: String([state.before, state.last]), next: edge.text))
                            }
                            if count >= UserHistory.minimumCount {
                                score += min(weights.historyBonusLimit, weights.historyBonus * log2(Double(count)))
                            }
                        }
                        // 詞裡面每兩個相鄰的字也查他打過幾次（不管當時後面還接什麼：工作、工作室都算「工作」）。
                        // 不查的話，拆成單字的走法每個字都能拿加分、完整的詞只拿一次，
                        // 「全部」會輸給打過幾次的「全＋不」（2026-12-17，17129 筆正確輸入裡 123 筆）。
                        if let history, edge.reading != nil, edge.text.count >= 2, weights.historyInternal > 0 {
                            let characters = Array(edge.text)
                            for index in characters.indices.dropFirst() {
                                let count = history.usage(of: String(characters[index - 1...index]))
                                if count >= UserHistory.minimumCount {
                                    score += min(weights.historyInternal, weights.historyBonus * log2(Double(count)))
                                }
                            }
                        }
                    } else if edge.punctuation != nil, state.language == .chinese {
                        score += contextScore(state.last, CharacterContext.sentenceEnd)
                    } else if edge.isRawKey, edge.text.first?.isNumber == true, state.language == .chinese {
                        score += contextScore(state.last, CharacterContext.beforeNumber)
                    }
                    var next = State(language: edge.language, last: lastCharacter(after: edge))
                    if edge.language == .chinese, edge.punctuation == nil, !next.last.isASCII {
                        // 這條邊有兩個字以上就取倒數第二個；只有一個字就是上一個狀態的最後一個字。
                        next.before = edge.text.count >= 2 ? edge.text[edge.text.index(edge.text.endIndex, offsetBy: -2)] : state.last
                    }
                    if score > best[edge.end][next]?.score ?? -.infinity {
                        best[edge.end][next] = (score, edge, state)
                    }
                }
            }
        }

        // 結尾：中文字收尾時也算一次「句子結束」的搭配（他不「在」比他不「再」常收尾）。
        func finalScore(_ state: State, _ entry: Entry) -> Double {
            entry.score + (state.language == .chinese ? contextScore(state.last, CharacterContext.sentenceEnd) : 0)
        }
        var path: [Edge] = []
        var position = keys.count
        var state: State?
        var top = -Double.infinity
        for (candidate, entry) in ordered(best[position]) where finalScore(candidate, entry) > top {
            top = finalScore(candidate, entry)
            state = candidate
        }
        while position > 0, let current = state, let step = best[position][current], let edge = step.edge {
            path.append(edge)
            position = edge.start
            state = step.previous
        }
        path.reverse()

        return path
    }

    private func resolve(_ path: [Edge], afterChinese: Bool) -> [Piece] {
        let fullWidth = punctuationForms(in: path, afterChinese: afterChinese)
        return path.enumerated().map { index, edge in
            var piece = Piece(
                language: edge.language, keys: edge.start..<edge.end, text: edge.text,
                reading: edge.reading, syllableEnds: edge.syllableEnds, isRawKey: edge.isRawKey
            )
            if let key = edge.punctuation {
                piece.language = fullWidth[index] ? .chinese : .english
                piece.text = String(fullWidth[index] ? Self.fullWidthPunctuation[key]! : key)
            }
            return piece
        }
    }

    /// 結尾若是「還沒按聲調、但確實是某個音節開頭」的 1–3 個鍵，回傳它的起點、注音符號，以及前面那段的解讀。
    /// 取最長的那種：打 a、up、go 的當下先顯示成 ㄇ、ㄧㄣ、ㄕㄟ，等下一鍵再決定，不會先顯示英文再跳成中文。
    /// 前面緊接著零散的英文字母時不算（打 abc 不會變成 abㄏ）。
    private func pendingSyllable(in keys: [Character]) -> (start: Int, symbols: String, head: [Edge])? {
        for count in stride(from: min(3, keys.count), through: 1, by: -1) {
            let start = keys.count - count
            let tail = keys[start...]
            guard tail.allSatisfy(Dachen.isSymbolKey) else { continue }
            // 單獨一個標點鍵（, . ;）就是標點，不當成韻母。
            if count == 1, Self.fullWidthPunctuation[keys[start]] != nil { continue }
            guard let symbols = Dachen.symbols(for: tail), lexicon.syllablePrefixes.contains(symbols) else { continue }
            let head = bestPath(Array(keys[..<start]))
            // 前面緊接著零散的英數字：純數字（100元）或兩個以上大寫字母的縮寫（OK、AI）可以接注音，
            // 其他（abc、Gi）多半是詞表沒收的英文字還沒打完，不顯示注音，免得每打一個字母就閃一下。
            let run = head.reversed().prefix { $0.isRawKey && keys[$0.start].isASCII && (keys[$0.start].isLetter || keys[$0.start].isNumber) }
                .map { keys[$0.start] }
            if !run.isEmpty, !run.allSatisfy(\.isNumber), !(run.count >= 2 && run.allSatisfy(\.isUppercase)) { continue }
            // 緊接在英文字母後面、合起來是英文字或英文字的開頭（hel → hello）：多半是英文還沒打完，照字母顯示。
            if start > 0, keys[start - 1].isASCIILetter, tail.allSatisfy(\.isASCIILetter) {
                let letters = String(keys[..<start].reversed().prefix(while: \.isASCIILetter).reversed()) + String(tail)
                if english.isWordOrPrefix(letters) { continue }
            }
            return (start, symbols, head)
        }
        return nil
    }

    /// 決定路徑上每個標點用全形（true）還是半形。
    /// - 夾在英數字中間的（v1.2、app.json、don't）一律半形。
    /// - 右括號跟著對應的左括號。
    /// - 其餘看整串：有中文就全形，純英文就半形。
    /// - 例外：純英文但接在中文後面時，括號用全形（使用者 2026-11-11：中文裡打 Mac』變成 Mac}）。
    private func punctuationForms(in path: [Edge], afterChinese: Bool) -> [Bool] {
        func isWord(_ edge: Edge) -> Bool { edge.punctuation == nil && edge.text != " " }
        func isAlphanumeric(_ character: Character?) -> Bool {
            character.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false
        }
        let words = path.filter(isWord)
        let chineseContext = words.isEmpty ? afterChinese : words.contains { $0.language == .chinese }

        var forms = Array(repeating: false, count: path.count)
        var openBrackets: [(key: Character, fullWidth: Bool)] = []
        for (index, edge) in path.enumerated() {
            guard let key = edge.punctuation else { continue }
            if let opener = Self.closingBrackets[key], let last = openBrackets.last, last.key == opener {
                forms[index] = openBrackets.removeLast().fullWidth
                continue
            }
            let previous = index > 0 && path[index - 1].language == .english && isWord(path[index - 1])
                ? path[index - 1].text.last : nil
            let next = index + 1 < path.count && path[index + 1].language == .english && isWord(path[index + 1])
                ? path[index + 1].text.first : nil
            forms[index] = chineseContext && !(isAlphanumeric(previous) && isAlphanumeric(next))
            let opens = Self.closingBrackets.values.contains(key)
            // 整段只有英文、但接在中文後面：括號照中文的（『Mac』、前面已送出『之後的 Mac』）。
            // 緊貼在英數字後面的左括號是程式寫法（foo(、arr[），維持半形。
            if !chineseContext, afterChinese, opens ? !isAlphanumeric(previous) : Self.closingBrackets[key] != nil {
                forms[index] = true
            }
            if opens { openBrackets.append((key, forms[index])) }
        }
        return forms
    }

    private func edges(in keys: [Character], from start: Int, options cache: inout [[SyllableOption]?]) -> [Edge] {
        var result: [Edge] = []

        let key = keys[start]
        // 非 ASCII 是已經定案的文字（選字窗或符號表選的），原樣輸出，也不讓其他邊跨過它。
        if let ascii = Self.decodedLiteral(key) {
            // 使用者指定照打的英文。
            return [Edge(start: start, end: start + 1, language: .english, text: String(ascii), score: 0)]
        }
        if !key.isASCII {
            return [Edge(start: start, end: start + 1, language: .chinese, text: String(key), score: 0)]
        }

        // 原樣輸出：保證任何輸入都有路可走。
        if let fullWidth = Self.fullWidthPunctuation[key] {
            // 兩條同分的邊，分別接在中文與英文狀態後面，讓標點不影響兩側的語言判斷。
            for language in [Language.chinese, .english] {
                result.append(Edge(
                    start: start, end: start + 1, language: language, text: String(fullWidth),
                    score: weights.punctuation, punctuation: key
                ))
            }
        } else {
            result.append(Edge(
                start: start, end: start + 1, language: .english, text: String(key),
                score: key == " " ? weights.rawSpace : key.isUppercase ? weights.rawUppercase : weights.rawKey,
                isRawKey: true
            ))
        }

        // 中文詞：從這裡一個音節一個音節接下去，每個前綴去查詞庫。
        // 一個詞裡最多修正一個打錯的音節。
        struct Chain {
            var reading = ""
            var ends: [Int] = []
            var penalty = 0.0
            /// 用了通用規則猜的修正（不是使用者自己的紀錄）：要成詞才採用。
            var isGuess = false
            /// 修正的那個音節是順序顛倒（或使用者自己更正過的打法）。
            var isReorder = false
            /// 修正的那個音節是個人紀錄、按鍵沒有變少。
            var keepsKeys = false
        }
        var chains = [Chain()]
        for _ in 0..<Self.maxSyllablesPerWord where !chains.isEmpty {
            var extended: [Chain] = []
            for chain in chains {
                let position = chain.ends.last ?? start
                if cache[position] == nil { cache[position] = syllableOptions(in: keys, from: position) }
                for option in cache[position]! {
                    if option.penalty < 0, chain.penalty < 0 { continue }
                    var next = chain
                    next.reading += next.reading.isEmpty ? option.reading : "-" + option.reading
                    next.ends.append(option.end)
                    next.penalty += option.penalty
                    if option.penalty < 0, (!option.isPersonal && !option.isStrong) || option.needsWord { next.isGuess = true }
                    if option.keepsKeys { next.keepsKeys = true }
                    if option.penalty < 0, option.isReorder || option.isPersonal { next.isReorder = true }
                    extended.append(next)
                    // 修正過的音節要連同旁邊的字組成一個夠常見的詞才採用：這是「使用者真的想打這個」最強的證據。
                    // 單一個字的修正太容易把 v3、x86 這類內容改掉。
                    // 用通用規則猜的才需要成詞佐證；個人紀錄可以單字套用。
                    // 但兩種修正都算「修正」，一樣不可以緊接在英數字後面（在 pieces 的動態規劃裡檢查）。
                    // 全是數字鍵的字（56 直、93 矮）緊接在數字後面時是在打數字（電話、編號、sha256），不轉成中文。
                    // 前一個數字是不是前一個中文字的一部分（影片 qu04 後面的 187）要看路徑，所以留到動態規劃裡檢查。
                    let isDigitOnly = keys[start..<option.end].allSatisfy(\.isASCIIDigit)
                    if let entry = entries(for: next.reading).first,
                       !next.isGuess || (next.ends.count >= 2 && entry.score >= weights.typoMinWordScore) {
                        // 最常見的同音詞之外，也帶上幾個分數相近的，讓上下文去挑。
                        // 使用者自己選過的詞優先，那時不再讓上下文改掉。
                        let isLearned = next.ends.count >= 2 && learnedChoice(for: next.reading) != nil
                        let homophones = isLearned || weights.context == 0
                            ? [entry]
                            : entries(for: next.reading).prefix(weights.homophones).filter { entry.score - $0.score <= weights.homophoneMargin }
                        for homophone in homophones {
                            result.append(Edge(
                                start: start, end: option.end, language: .chinese, text: homophone.text,
                                score: homophone.score + next.penalty + weights.chineseWord, reading: next.reading,
                                syllableEnds: next.ends, isCorrection: next.penalty < 0, isReorder: next.isReorder,
                                isPersonalWord: next.keepsKeys && next.ends.count >= 2
                                    && homophone.score >= weights.typoMinWordScore, isDigitOnly: isDigitOnly
                            ))
                        }
                    }
                }
            }
            chains = extended
        }

        // 英文詞：必須從字母串的開頭起算，避免從音節中間認出英文字（如「今」rup 裡的 up）。
        // 結尾不限，因為英文後面可以直接接中文（code + ji3）。
        // 中間可以有數字（mp4、x86），但要從字母開始；這類字只有收在常用表裡的才認得。
        if englishEnabled, keys[start].isASCIILetter, start == 0 || !keys[start - 1].isASCIILetter {
            var end = start
            while end < keys.count, keys[end].isASCIILetter || keys[end].isASCIIDigit {
                end += 1
                let word = String(keys[start..<end])
                guard let tier = english.tier(of: word) else { continue }
                let score = word.contains(where: \.isNumber) ? weights.alphanumericWord
                    : tier == .common ? weights.commonWord : weights.dictionaryWord
                result.append(Edge(start: start, end: end, language: .english, text: word, score: score))
            }
        }
        return result
    }
}

// MARK: - 打錯容錯

extension Segmenter {
    /// 從某個位置起可以解讀成哪些音節：照標準打法的那一個（如果成立），加上修正手誤後的可能。
    /// 修正三種常見的手誤，各有代價：
    /// 1. 按鍵順序顛倒（su3 打成 s3u、us3）
    /// 2. 漏按聲調就接著打下一個字（su3cl3 打成 sucl3）
    /// 3. 其中一鍵按到隔壁（su3 打成 sy3）
    ///
    /// 修正必須有「使用者確實在打注音」的證據，否則會把 npm、cpu、100 這類內容改成中文：
    /// - 一定要有數字聲調鍵（3 4 6 7）。空白當聲調的一聲不修，因為空白也是英文的分隔。
    /// - 音節裡至少要有一個字母鍵，全是數字與符號的當成數字（3.5、100）。
    /// - 修正後要能和旁邊的字組成常見的詞（在 `edges` 裡檢查）。
    private func syllableOptions(in keys: [Character], from start: Int) -> [SyllableOption] {
        var options: [SyllableOption] = []
        var seen: Set<String> = []
        func add(_ reading: String, _ end: Int, _ penalty: Double, isStrong: Bool = false, isReorder: Bool = false) {
            guard lexicon.syllables.contains(reading) else { return }
            guard seen.insert("\(reading)@\(end)").inserted else {
                // 同一個解讀已經有「只更正過一次、要成詞」的個人紀錄：通用規則若證據更強（單字也修），不要被它擋掉。
                if isStrong, let index = options.firstIndex(where: { $0.reading == reading && $0.end == end && $0.needsWord }) {
                    options[index].needsWord = false
                    options[index].isStrong = true
                    options[index].isReorder = options[index].isReorder || isReorder
                }
                return
            }
            options.append(SyllableOption(reading: reading, end: end, penalty: penalty, isStrong: isStrong, isReorder: isReorder))
        }
        if let exact = Dachen.syllable(in: keys, from: start) { add(exact.reading, exact.end, 0) }
        guard weights.typoTolerance else { return options }
        let habits = typos?.habits ?? []
        let strayKeys = typos?.strayKeys ?? []

        // 使用者自己更正過兩次以上的錯：直接當成他想打的那個音節。
        if let typos {
            for length in 2...5 where start + length <= keys.count {
                let span = String(keys[start..<start + length])
                let confirmed = typos.intended(for: span)
                guard let intended = confirmed ?? typos.observed(for: span),
                      let syllable = Dachen.syllable(in: Array(intended), from: 0), syllable.end == intended.count,
                      lexicon.syllables.contains(syllable.reading),
                      seen.insert("\(syllable.reading)@\(start + length)").inserted else { continue }
                options.append(SyllableOption(
                    reading: syllable.reading, end: start + length, penalty: weights.typoPersonal, isPersonal: true,
                    needsWord: confirmed == nil, keepsKeys: typos.mayCoverRawKeys(span)
                ))
            }
        }

        func isToneDigit(_ key: Character) -> Bool { key != " " && Dachen.tones[key] != nil }
        func hasLetterSymbol(_ range: Range<Int>) -> Bool {
            keys[range].contains { Dachen.isSymbolKey($0) && $0.isLetter }
        }
        // 聲調鍵開頭的不修：那個聲調多半屬於前一個字。
        guard start < keys.count, Dachen.tones[keys[start]] == nil else { return options }

        // 1. 順序顛倒：接下來 2–4 個鍵剛好是「聲母、介音、韻母各至多一個＋一個聲調」，只是順序不對。
        // 除了聲調還夾著數字或符號鍵（k27 的 2、ur8 的 8）時，英文不會這樣打：單字也修；
        // 空白當一聲的只修三個鍵加空白的（ur8 ），兩個鍵的（u2 ）太短，可能是代號。
        for length in 2...4 where start + length <= keys.count {
            let range = start..<start + length
            let hasNonLetterSymbol = keys[range].contains { Dachen.isSymbolKey($0) && !$0.isLetter && Dachen.tones[$0] == nil }
            // 空白當一聲：三個鍵加空白的都修（ur8 、uvp ），全是字母的要成詞，除非使用者習慣顛倒順序；
            // 使用者習慣顛倒順序時，兩個鍵加空白（8w ）也修。修正只用在沒認出來的鍵上，所以不會改到英文字。
            let spaceToneAllowed = length == 4 || (hasNonLetterSymbol && habits.contains(.reordered))
            // 一聲的空白按在韻母前面（5 / 想打「爭」、uv p 想打「心」）：空白後面只剩一個韻母鍵。
            let spaceBeforeRime = length >= 3 && keys[range.upperBound - 2] == " " && Dachen.rimes[keys[range.upperBound - 1]] != nil
                && !keys[range.lowerBound..<range.upperBound - 2].contains(" ")
            guard keys[range].contains(where: isToneDigit) || (spaceToneAllowed && keys[range.upperBound - 1] == " ") || spaceBeforeRime,
                  hasLetterSymbol(range), let reading = Dachen.syllable(fromUnordered: keys[range]) else { continue }
            add(reading, range.upperBound, weights.typoOrder, isStrong: hasNonLetterSymbol || habits.contains(.reordered), isReorder: true)
        }

        // 2. 漏按聲調：2–3 個注音鍵後面緊接著一個打對的、帶數字聲調的音節。
        for length in 2...3 where start + length < keys.count {
            let range = start..<start + length
            // 剛好是英文字的（up、so）不當成漏聲調。
            guard hasLetterSymbol(range), english.tier(of: String(keys[range])) == nil,
                  let symbols = Dachen.symbols(for: keys[range]),
                  let next = Dachen.syllable(in: keys, from: range.upperBound),
                  lexicon.syllables.contains(next.reading), isToneDigit(keys[next.end - 1]) else { continue }
            // 用標點鍵當韻母的（ru, 的 ㄝ）英文不會這樣打：單字也修。
            let hasPunctuationFinal = keys[range].contains { Self.punctuationFinalKeys.contains($0) || $0 == "/" }
            for tone in Dachen.tones.values { add(symbols + tone, range.upperBound, weights.typoMissingTone, isStrong: hasPunctuationFinal) }
        }

        // 3. 按到隔壁鍵：把其中一個注音鍵換成鍵盤上相鄰的鍵後，照標準打法能成立。聲調鍵本身不換。
        // 只修字母鍵：數字鍵按錯和「本來就想打數字」（x86、v3）分不出來。
        for offset in 0..<3 where start + offset < keys.count && keys[start + offset].isLetter {
            for neighbor in Dachen.neighbors[keys[start + offset]] ?? [] where Dachen.isSymbolKey(neighbor) {
                var corrected = keys
                corrected[start + offset] = neighbor
                guard let syllable = Dachen.syllable(in: corrected, from: start), syllable.end - 1 > start + offset,
                      isToneDigit(keys[syllable.end - 1]), hasLetterSymbol(start..<syllable.end) else { continue }
                add(syllable.reading, syllable.end, weights.typoNeighbor)
            }
        }

        // 3b. 聲調鍵按到隔壁鍵（想按 4 按成 5）：只在使用者習慣犯這種錯時才修。
        // 打錯的那個鍵本身不是聲調（是的話整個音節本來就成立），換成相鄰的聲調鍵後要剛好結束在那一鍵。
        if habits.contains(.toneNeighbor) {
            for offset in 1...3 where start + offset < keys.count {
                let typed = keys[start + offset]
                guard !isToneDigit(typed), typed != " " else { continue }
                for tone in "3467" where Dachen.neighbors[tone]?.contains(typed) == true {
                    var corrected = keys
                    corrected[start + offset] = tone
                    guard let syllable = Dachen.syllable(in: corrected, from: start), syllable.end == start + offset + 1,
                          hasLetterSymbol(start..<start + offset) else { continue }
                    // 只有打錯的鍵是數字列（5 按成 4 的隔壁）才自動修；字母鍵（w e r…）太像英文
                    // （.tw、.vue、.de），只放進 ↓ 候選，不蓋掉照打的英文。
                    add(syllable.reading, syllable.end, weights.typoNeighbor, isStrong: typed.isNumber)
                }
            }
        }

        // 4. 多按一鍵：3–5 個鍵、以數字聲調結尾，拿掉其中一個字母鍵就照標準打法成立（urup4 → rup4）。
        // 使用者習慣多按一鍵時，夾著數字或符號鍵、空白當一聲的（yl; ）也修。
        for length in 3...5 where start + length <= keys.count {
            let range = start..<start + length
            let hasNonLetterSymbol = keys[range].contains { Dachen.isSymbolKey($0) && !$0.isLetter && Dachen.tones[$0] == nil }
            let last = keys[range.upperBound - 1]
            guard isToneDigit(last) || (last == " " && hasNonLetterSymbol && habits.contains(.extraKey)),
                  hasLetterSymbol(range) else { continue }
            // 只拿掉字母鍵：數字鍵可能是真的數字（3個、4點）；使用者自己常誤觸的鍵（數字、空白）例外。
            for index in range.dropLast() where keys[index].isLetter || strayKeys.contains(keys[index]) {
                // 從這個鍵到結尾本身就是打對的一個字（ekg4 的 g4＝是），前面又是沒打聲調的注音（ek）：
                // 是漏了聲調接著打下一個字（這個是），不是多按一鍵，否則後面那個字會被吃掉。
                if index - start >= 2, Dachen.symbols(for: keys[start..<index]) != nil,
                   let rest = Dachen.syllable(in: keys, from: index), rest.end == range.upperBound { continue }
                var trimmed = Array(keys[range])
                trimmed.remove(at: index - start)
                guard let syllable = Dachen.syllable(in: trimmed, from: 0), syllable.end == trimmed.count else { continue }
                add(syllable.reading, range.upperBound, weights.typoExtraKey,
                    isStrong: habits.contains(.extraKey) || strayKeys.contains(keys[index]))
            }
        }

        // 5. 漏按介音：聲母＋韻母＋數字聲調三個鍵，在聲母後面補上 ㄧ、ㄨ、ㄩ 就成立（ho4 → hjo4）。
        // 兩個鍵的（s3、v3）不補，太像代號。
        for length in 3...3 where start + length <= keys.count && isToneDigit(keys[start + length - 1]) {
            let range = start..<start + length
            guard hasLetterSymbol(range) else { continue }
            for medial: Character in ["u", "j", "m"] {
                var filled = Array(keys[range])
                filled.insert(medial, at: 1)
                guard let syllable = Dachen.syllable(in: filled, from: 0), syllable.end == filled.count else { continue }
                add(syllable.reading, range.upperBound, weights.typoMissingMedial, isStrong: habits.contains(.missingKey))
            }
        }
        return options
    }
}

private extension Character {
    var isASCIILetter: Bool { isASCII && isLetter }
    var isASCIIDigit: Bool { isASCII && isNumber }
}
