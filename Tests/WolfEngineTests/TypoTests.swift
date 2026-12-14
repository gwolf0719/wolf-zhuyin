import Foundation
import Testing
@testable import WolfEngine

private let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let segmenter = Segmenter(lexicon: try! Lexicon(contentsOf: root.appendingPathComponent("Data/mcbopomofo/data.txt")))
private let strict: Segmenter = {
    var copy = segmenter
    copy.weights.typoTolerance = false
    return copy
}()

private func text(_ keys: String, _ engine: Segmenter = segmenter) -> String {
    engine.segment(keys).map(\.text).joined()
}

private func lines(_ path: String) -> [String] {
    let content = try! String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    return content.split(separator: "\n").filter { !$0.hasPrefix("#") }.map(String.init)
}

@Test(arguments: [
    ("s3ucl3", "你好"),      // 聲調按太早
    ("us3cl3", "你好"),      // 前兩鍵顛倒
    ("sucl3", "你好"),       // 漏按聲調
    ("sy3cl3", "你好"),      // u 按成隔壁的 y
    ("ur8 g;4", "加上"),     // 空白當一聲、順序顛倒，夾著數字鍵 8
    ("tj/6uvp ", "重新"),    // 空白當一聲、全是字母的順序顛倒：要成詞才修
    ("ji3283nj04k27", "我打算的"), // 單字順序顛倒，夾著數字鍵 2：不必成詞也修
])
func recoversMistypedZhuyin(keys: String, expected: String) {
    #expect(text(keys) == expected)
}

/// 不變式：沒打錯的內容，開不開容錯結果都一樣。
@Test func toleranceDoesNotChangeCorrectInput() {
    let evaluation = Evaluation(segmenter: segmenter)
    for sentence in lines("Eval/dev.txt") + lines("Eval/test.txt") {
        guard let typed = evaluation.type(sentence) else { continue }
        #expect(text(typed.keys) == text(typed.keys, strict), "\(sentence)（\(typed.keys)）")
    }
}

/// 不變式：詞庫裡常見的中文詞照標準打法輸入時，開不開容錯結果都一樣。
@Test func toleranceDoesNotChangeCommonChineseWords() {
    let evaluation = Evaluation(segmenter: segmenter)
    var wrong: [String] = []
    var total = 0
    for entries in segmenter.lexicon.entries.values {
        guard let entry = entries.first, entry.score > -5.5, let typed = evaluation.type(entry.text) else { continue }
        total += 1
        if text(typed.keys) != text(typed.keys, strict) { wrong.append("\(entry.text)(\(typed.keys))→\(text(typed.keys))") }
    }
    #expect(total > 10000)
    #expect(wrong.isEmpty, "\(wrong.count)/\(total)：\(wrong.prefix(30))")
}

/// 不變式：英文字不可以被「修正」成中文——單獨打、接在中文後面、接在空白後面都一樣。
@Test func toleranceNeverRewritesEnglish() {
    let terms = lines("Eval/english-terms.txt").flatMap { $0.split(separator: " ").map(String.init) }
    let dictionary = try! String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8)
        .split(separator: "\n").filter { $0.count >= 3 && $0.allSatisfy { $0.isLowercase } }
    var sample = terms
    var index = 0
    while index < dictionary.count {
        sample.append(String(dictionary[index]))
        index += 97
    }
    var wrong: [String] = []
    for word in sample {
        for keys in [word, word + " ", "ji3m/4" + word, "ji3m/4 " + word, "hello " + word, word + "2k7"] {
            if text(keys) != text(keys, strict) { wrong.append("\(keys)→\(text(keys))") }
        }
    }
    #expect(sample.count > 2000)
    #expect(wrong.isEmpty, "\(wrong.count) 個：\(wrong.prefix(40))")
}

/// 量測：把評測集每個中文音節各弄錯一次，看有多少能還原成沒打錯時的結果。
/// 門檻隨實測結果調整，只准往上。
@Test func typoRecoveryRate() {
    let evaluation = Evaluation(segmenter: segmenter)
    var total = ["順序顛倒": 0, "漏按聲調": 0, "按到隔壁": 0]
    var recovered = total
    for sentence in lines("Eval/dev.txt") + lines("Eval/test.txt") {
        guard let typed = evaluation.type(sentence) else { continue }
        let keys = Array(typed.keys)
        let baseline = text(typed.keys, strict)
        var mutations: [(String, [Character])] = []
        for piece in strict.pieces(keys, afterChinese: true, showPending: false) where piece.reading != nil {
            var start = piece.keys.lowerBound
            for end in piece.syllableEnds {
                defer { start = end }
                guard end - start >= 2 else { continue }
                // 順序顛倒：音節內相鄰兩鍵互換。
                for position in start..<end - 1 where keys[position] != keys[position + 1] {
                    var mutated = keys
                    mutated.swapAt(position, position + 1)
                    mutations.append(("順序顛倒", mutated))
                }
                // 漏按聲調：後面還有字、而且這個音節至少兩個注音符號。
                if end < keys.count, end - start >= 3 {
                    var mutated = keys
                    mutated.remove(at: end - 1)
                    mutations.append(("漏按聲調", mutated))
                }
                // 按到隔壁：每個鍵換成每個相鄰鍵。
                for position in start..<end {
                    for neighbor in Dachen.neighbors[keys[position]] ?? [] {
                        var mutated = keys
                        mutated[position] = neighbor
                        mutations.append(("按到隔壁", mutated))
                    }
                }
            }
        }
        for (kind, mutated) in mutations {
            total[kind]! += 1
            if text(String(mutated)) == baseline { recovered[kind]! += 1 }
        }
    }
    for kind in total.keys.sorted() {
        let rate = Double(recovered[kind]!) / Double(max(total[kind]!, 1))
        print("打錯還原率 \(kind)：\(recovered[kind]!)/\(total[kind]!)（\(String(format: "%.1f", rate * 100))%）")
    }
    // 2026-11-10 改成「打得出正確注音的照打」之後，按到隔壁鍵多半剛好是另一個正確的音節，
    // 不再自動修（改由選字窗提供），所以這一項從 21% 降到 17%。這是刻意的取捨。
    for (kind, floor) in ["順序顛倒": 0.45, "漏按聲調": 0.38, "按到隔壁": 0.17] {
        #expect(Double(recovered[kind]!) / Double(total[kind]!) >= floor, "\(kind)")
    }
}

/// 夾數字的代號不可以被當成打錯的注音。
@Test(arguments: ["x86", "v3", "k8s", "e2e", "p2p", "h2o", "u2 ", "b2b ", "ok2 "])
func codesWithDigitsStayAsTyped(keys: String) {
    #expect(segmenter.segment(keys).map(\.text).joined() == keys)
}

/// 打錯的類型判斷。
@Test(arguments: [
    ("uv84", "vu84", UserTypos.Kind.reordered),
    ("urup4", "rup4", .extraKey),
    ("ho4", "hjo4", .missingKey),
])
func typoKindClassification(mistyped: String, intended: String, kind: UserTypos.Kind) {
    #expect(UserTypos.kind(Array(mistyped), Array(intended)) == kind)
}

/// 同一類打錯更正滿 3 次就成為習慣：沒看過的同類打錯，單字也直接修。
@Test func habitsGeneralizeToUnseenTypos() {
    var personal = segmenter
    // 還不是習慣：「ek7」順序顛倒、只有字母和聲調，單獨一個字要成詞才修，所以不修。
    personal.typos = UserTypos(corrections: ["uv84": ["vu84": 1], "ke6": ["ek6": 1]])
    #expect(personal.segment("ke7").map(\.text).joined() == "ke7")
    // 第三次順序顛倒的更正之後，成為習慣。
    personal.typos = UserTypos(corrections: ["uv84": ["vu84": 1], "ke6": ["ek6": 1], "ux;3": ["xu;3": 1]])
    #expect(personal.typos?.habits == [.reordered])
    #expect(personal.segment("ke7").map(\.text).joined() == "個")
    // 習慣多按一鍵：沒看過的 uru.4 也修成「就」。
    personal.typos = UserTypos(corrections: ["urup4": ["rup4": 2], "tr/6": ["t/6": 1]])
    #expect(personal.segment("uru.4").map(\.text).joined() == "就")
    // 習慣也不能改掉夾數字的代號。
    for code in ["x86", "v3", "k8s", "e2e", "h2o"] { #expect(personal.segment(code).map(\.text).joined() == code) }
}

/// 重複更正過的順序顛倒，開頭是數字或符號鍵時也修（2026-12-01：9y4 更正 8 次，句首仍出「9字」）。
@Test func confirmedReorderCoversLeadingDigitOrSymbol() {
    var personal = segmenter
    personal.typos = UserTypos(corrections: ["9y4": ["y94": 2], "/t6": ["t/6": 2], "823": ["283": 2]])
    func text(_ keys: String) -> String { personal.segment(keys).map(\.text).joined() }
    #expect(text("9y4") == "在")
    #expect(text("/t6") == "成")
    #expect(text("/t6ej/ ") == "成功")
    // 全是數字的仍是數字；緊接在數字後面的不修。
    #expect(text("823") == "823")
    #expect(!text("129y4").contains("在"))
    // 只更正過一次的不算：9 照打。
    personal.typos = UserTypos(corrections: ["9y4": ["y94": 1]])
    #expect(text("9y4").hasPrefix("9"))
}

/// 帶數字聲調的打錯更正一次就記住；空白當一聲的要兩次。
@Test func personalTypoThresholdDependsOnTone() {
    let typos = UserTypos(corrections: ["s3u": ["su3": 1], "ur, ": ["ru, ": 1]])
    #expect(typos.intended(for: "s3u") == "su3")
    #expect(typos.intended(for: "ur, ") == nil)
}

/// 一般規則：多按一鍵、漏按介音，修正後要能成詞。
@Test func extraKeyAndMissingMedialNeedAWord() {
    // 「進步」：rup4 多按一個 u。
    #expect(text("urup41j4") == "進步")
    // 「脆弱」：漏按 ㄨ。
    #expect(text("ho4bji4") == "脆弱")
}

/// 打得出正確注音的照打，不自動修正。修正改由選字窗提供。
/// 例外（使用者 2026-11-27 要求「有推薦就採用」）：聲調後面落單的韻母數字（我自9家 → 我在家），見下面的測試。
@Test func validInputIsNeverAutoCorrected() {
    #expect(text("vu.3") == "朽")
    #expect(text("cl3,g4.") == "好，是。")
    #expect(text("ji32u/4xk75ek41u042; ") == "我定了5個便當")
    // 有使用者習慣時也一樣。
    var personal = segmenter
    personal.typos = UserTypos(corrections: [
        "vu.3": ["u.3": 3], "urup4": ["rup4": 3], "uv84": ["vu84": 3], "ho4": ["hjo4": 3],
    ])
    #expect(personal.typos?.habits == [.reordered, .extraKey, .missingKey])
    #expect(personal.segment("vu.3").map(\.text).joined() == "朽")
    #expect(personal.segment("ji32u/4xk75ek41u042; ").map(\.text).joined() == "我定了5個便當")
    // 選字窗裡有修正的候選。
    #expect(segmenter.candidates("vu.3").contains { $0.text == "有" })
}

/// 不變式：詞庫常用詞照標準按法打，套上各種打錯習慣後結果不變。
@Test func habitsNeverChangeCorrectInput() {
    var personal = segmenter
    personal.typos = UserTypos(corrections: ["uv84": ["vu84": 3], "urup4": ["rup4": 3], "ho4": ["hjo4": 3]])
    let evaluation = Evaluation(segmenter: segmenter)
    var wrong: [String] = []
    var index = 0
    for entries in segmenter.lexicon.entries.values {
        index += 1
        guard index % 7 == 0, let entry = entries.first, entry.score > -5.5, let typed = evaluation.type(entry.text) else { continue }
        if personal.segment(typed.keys).map(\.text).joined() != text(typed.keys) { wrong.append(typed.keys) }
        // 詞後面的逗號、句號不可以被併進前一個字（好， 不會變成別的字）。
        // 只看本來就轉得出這個詞的（mp3、單獨的聲調鍵會被當成英數字，標點規則不同）。
        // 每四個詞抽一個檢查，免得這個測試拖慢整組（其他測試有量時間的）。
        for mark in [(",", "，"), (".", "。")] where index % 28 == 0 && text(typed.keys) == entry.text {
            for converter in [segmenter, personal] where converter.segment(typed.keys + mark.0).map(\.text).joined() != text(typed.keys) + mark.1 {
                wrong.append(typed.keys + mark.0)
            }
        }
    }
    #expect(wrong.isEmpty, "\(wrong.prefix(20))")
}


/// 聲調鍵按在最後一個韻母鍵前面（qu40 想打「片」）：結尾的直接換成更正的字詞（使用者 2026-11-26 要求），
/// 能成詞的（影片、我在）優先；照打的解讀（譬0、我自9）在選字窗第二個。
@Test(arguments: [("u/3qu40", "影片", "影譬0"), ("qu40", "片", "譬0"), ("vu48", "下", "系8"), ("ji3y49", "我在", "我自9")])
func trailingToneBeforeFinalIsSwapped(typed: String, expected: String, raw: String) {
    #expect(segmenter.segment(typed).map(\.text).joined() == expected)
    #expect(segmenter.segment(typed, showPending: true).map(\.text).joined() == expected)
    #expect(segmenter.candidates(typed).prefix(2).map(\.text) == [expected, raw])
}

/// 句中的也換（我自9家 → 我在家）；後面接數字或單位（是9點、共8個）、或是標點（是。）照打。
@Test func toneBeforeFinalInTheMiddle() {
    #expect(text("ji3y49ru8 ") == "我在家")
    #expect(text("u/3qu40ji3") == "影片我")
    #expect(text("g492u03") == "是9點")
    #expect(text("ej/48ek7") == "共8個")
    #expect(text("ji3g4.") == "我是。")
}

/// 聲調按在 ㄝ ㄡ ㄤ（逗號、句號、分號鍵）前面：和前面的字成詞、照打的不成詞時才換（總集， → 總結）；
/// 單字的不換，更正放在選字窗；沒打聲調就送出的（ru,）換成最常見的字，不送出英文字母。
@Test func toneBeforePunctuationKeyNeedsAWord() {
    #expect(text("yj/3ru6,") == "總結")
    #expect(text("yj/3ru6,ji3") == "總結我")
    #expect(text("vu,4vu7,") == "謝謝")
    #expect(text("ru6,") == "及，")
    #expect(segmenter.candidates("ru6,").first?.text == "結")
    #expect(text("dk3g4,") == "可是，")
    #expect(text("ru4u4,ji3") == "記憶，我")
    // 漏打聲調、韻母是標點鍵。
    #expect(text("ru,") == "接")
    #expect(segmenter.segment("ru,", showPending: true).map(\.text).joined() == "ㄐㄧㄝ")
    #expect(text("ji3ru,2k7") == "我接的")
    #expect(text("rm") == "rm")
    #expect(text("v8") == "v8")
    #expect(text("hello,ji3") == "hello，我")
}

/// 有順序顛倒習慣時，整串都沒認出來的單字也採用推薦（jci4 → 或）；沒有習慣時要成詞才修。v3、x86 這類照打。
@Test func reorderedSingleCharacterIsCorrected() {
    var personal = segmenter
    personal.typos = UserTypos(corrections: ["ke6": ["ek6": 1], "ux;3": ["xu;3": 1], "uv84": ["vu84": 1]])
    #expect(personal.segment("jci4").map(\.text).joined() == "或")
    #expect(personal.segment("ji3jci4ji3").map(\.text).joined() == "我或我")
    #expect(personal.segment("url").map(\.text).joined() == "url")
    #expect(text("v3") == "v3")
    #expect(text("x86") == "x86")
    #expect(text("ji3m/4npm") == "我用npm")
}

/// 有順序顛倒、漏打聲調習慣的使用者（輸入法實際的狀況）：組字區也顯示更正後的字，不會顯示成「譬ㄢ」。
/// 2026-11-27 使用者回報「還是沒有優先採用推薦詞」：當時只用沒有學習紀錄的轉換器驗證，漏了這個。
@Test func toneBeforeFinalWithPersonalHabitsShowsCorrection() {
    var personal = segmenter
    personal.typos = UserTypos(corrections: [
        "ke6": ["ek6": 1], "ux;3": ["xu;3": 1], "jci4": ["cji4": 1], "ru,": ["ru, ": 1], "u5": ["u ": 2], "ru6,": ["ru,6": 1],
    ])
    for (typed, expected) in [("qu40", "片"), ("u/3qu40", "影片"), ("vu48", "下")] {
        #expect(personal.segment(typed, showPending: true).map(\.text).joined() == expected)
        #expect(personal.segment(typed).map(\.text).joined() == expected)
        #expect(personal.candidates(typed).first?.text == expected)
    }
    #expect(personal.candidates("qu40").prefix(2).map(\.text) == ["片", "譬0"])
    #expect(personal.segment("g492u03").map(\.text).joined() == "是9點")
}

/// 選回照打的解讀：譬0 就送出譬0。
@Test func choosingRawReadingAfterToneSwap() {
    var composer = Composer(segmenter: segmenter)
    for key in "qu40" { _ = composer.handle(.character(key)) }
    #expect(composer.handle(.down).candidates.prefix(2) == ["片", "譬0"])
    _ = composer.handle(.character("2"))
    #expect(composer.handle(.enter).commit == "譬0")
}

/// 選了之後整段換掉：「影譬0」選「影片」就是「影片」，不會留下 0。
@Test func choosingToneBeforeFinalCandidateReplacesTheDigit() {
    var composer = Composer(segmenter: segmenter)
    for key in "u/3qu40" { _ = composer.handle(.character(key)) }
    #expect(composer.handle(.down).candidates.first == "影片")
    _ = composer.handle(.character("1"))
    #expect(composer.handle(.enter).commit == "影片")
}

/// 一聲的空白按在韻母前面（tj / 想打「充」、uv p 想打「新」）：和聲調數字按早了一樣處理。
/// 後面是真的數字（他 8算）不可以被當成多按的鍵刪掉。
@Test func spaceBeforeRimeIsReordered() {
    var personal = segmenter
    personal.typos = UserTypos(corrections: ["ke6": ["ek6": 1], "ux;3": ["xu;3": 1], "uv84": ["vu84": 1], "38": ["8": 3], "u8": ["8": 3]])
    for converter in [segmenter, personal] {
        #expect(converter.segment("tj /").map(\.text).joined() == "充")
        #expect(converter.segment("tj /", showPending: true).map(\.text).joined() == "充")
        #expect(converter.segment("w8 8nj04").map(\.text).joined() == "他8算")
        #expect(converter.segment("cl38nj04").map(\.text).joined() == "好8算")
    }
    #expect(["新", "心"].contains(personal.segment("uv p").map(\.text).joined()))
}

/// 單字選過一次不會蓋過前後文：選過「各」之後，「一個、5個」還是「個」（2026-11-27 使用者的紀錄裡變成「一各」）。
/// 選字窗第一個永遠是組字區現在顯示的字。
@Test func learnedSingleCharacterDoesNotOverrideContext() {
    var personal = segmenter
    let phrases = UserPhrases()
    phrases.learn(reading: "ㄍㄜˋ", text: "各")
    personal.userPhrases = phrases
    #expect(personal.segment("u ek4").map(\.text).joined() == "一個")
    #expect(personal.segment("ji32u/4xk75ek41u042; ").map(\.text).joined() == "我定了5個便當")
    for keys in ["ek4", "u ek4", "ek4g4"] {
        #expect(personal.candidates(keys).first?.text.last == personal.segment(keys).map(\.text).joined().last)
    }
}

/// 每次更正都記下時間，之後才查得出「最近幾天錯了什麼」；紀錄有上限。
@Test func correctionsAreLoggedWithTime() {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("wolf-test-\(UUID().uuidString)/typos.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let typos = UserTypos(fileURL: url)
    typos.learn(mistyped: "9y4", intended: "y94", at: Date(timeIntervalSince1970: 1000))
    typos.learn(mistyped: "uv ", intended: "vu ", at: Date(timeIntervalSince1970: 2000))
    typos.flush()
    #expect(UserTypos.log(besides: url) == [
        .init(date: Date(timeIntervalSince1970: 1000), mistyped: "9y4", intended: "y94"),
        .init(date: Date(timeIntervalSince1970: 2000), mistyped: "uv ", intended: "vu "),
    ])
    // 超過上限：下次啟動只留後半，最新的還在，新的更正照樣接在後面。
    let logURL = url.deletingLastPathComponent().appendingPathComponent("typos-log.tsv")
    let line = "5\ts3u\tsu3\n"
    try? Data((String(repeating: line, count: UserTypos.maximumLogBytes / line.utf8.count + 10) + "9\tke6\tek6\n").utf8).write(to: logURL)
    let reopened = UserTypos(fileURL: url)
    reopened.learn(mistyped: "uv84", intended: "vu84", at: Date(timeIntervalSince1970: 10))
    reopened.flush()
    let log = UserTypos.log(besides: url)
    #expect(((try? Data(contentsOf: logURL).count) ?? 0) < UserTypos.maximumLogBytes * 2 / 3)
    #expect(log.suffix(2).map(\.mistyped) == ["ke6", "uv84"])
    #expect(log.first?.mistyped == "s3u")
    // 使用者刪掉一筆打錯，時間紀錄裡也跟著刪。
    reopened.remove(mistyped: "s3u", intended: "su3")
    reopened.flush()
    #expect(UserTypos.log(besides: url).map(\.mistyped) == ["ke6", "uv84"])
}

/// 個人紀錄和旁邊的字成詞時就修：只更正過一次的也算，也可以蓋掉原樣輸出的數字或符號鍵
/// （2026-12-01：單字沒修好的打錯放進常用詞裡，原本只修好 11%）。
@Test func personalRecordsApplyWhenTheyFormAWord() {
    var personal = segmenter
    personal.typos = UserTypos(corrections: [
        "014": ["104": 1], "5k": ["5k4": 1], ";g4": ["g;4": 1], "1w96": ["w96": 1], "13": ["183": 2],
    ])
    func text(_ keys: String) -> String { personal.segment(keys).map(\.text).joined() }
    #expect(text("5j3014") == "主辦")
    #expect(text("5ku;4") == "這樣")
    #expect(text("a83;g4") == "馬上")
    // 只更正過一次、沒有成詞：照打。
    #expect(text("5k") == "5k")
    // 不成詞的數字仍是數字。
    #expect(text("2u4014cl4").contains("014"))
    // 按鍵會變少的（多按的 1）和後面接單位的純數字（13個）不蓋掉數字。
    #expect(text("1w965j/ ") == "1台中")
    #expect(text("2u413ek7").contains("13"))
    // 英文與代號不受影響。
    for code in ["git status", "npm run", "x86", "v3"] { #expect(text(code) == code) }
}

/// 2026-12-08 一週的打錯紀錄：兩個鍵的純數字（28 想打「大」）重複更正過、成詞就修；
/// 同一個鍵連按兩次（55k4 想打「這」）成詞就修；漏聲調接著打下一個字時，下一個字不可以被當成多按的鍵吃掉。
@Test func repeatedDigitPairsAndDoubledKeysApplyWhenTheyFormAWord() {
    var personal = segmenter
    personal.typos = UserTypos(corrections: [
        "28": ["284": 2], "40": ["04": 2], "24": ["2l4": 1], "55k4": ["5k4": 1], "22k7": ["2k7": 1], "1w96": ["w96": 1],
    ])
    func text(_ keys: String) -> String { personal.segment(keys).map(\.text).joined() }
    #expect(text("28ru8 ") == "大家")
    #expect(text("2;340g4") == "檔案是")
    #expect(text("55k4ek7") == "這個")
    #expect(text("22k7cj84") == "的話")
    // 只更正過一次的兩鍵純數字照打。
    #expect(text("24ru8 ").hasPrefix("24"))
    // 後面接數字或單位、或不成詞時是在打數字。
    #expect(text("ji3u.328ek7") == "我有28個")
    #expect(text("ji3u.340ek7") == "我有40個")
    #expect(text("g428u.4").contains("28"))
    // 不是連按同一個鍵的多按仍然照打。
    #expect(text("1w965j/ ") == "1台中")
}

/// 漏了聲調接著打下一個字（5k4ekg4 想打「這個是」）：g4 本身是打對的字，不可以當成 ek4 多按了 g 而吃掉「是」。
@Test func missingToneDoesNotSwallowTheNextSyllable() {
    var personal = segmenter
    personal.typos = UserTypos(corrections: ["urup4": ["rup4": 3], "ekg": ["ek7": 3], "22k7": ["2k7": 3]])
    func text(_ keys: String) -> String { personal.segment(keys).map(\.text).joined() }
    #expect(text("5k4ekg4") == "這個是")
    #expect(text("u ekg4") == "一個是")
    #expect(segmenter.segment("5k4ekg4").map(\.text).joined() == "這個是")
    // 真的多按一鍵的仍然修。
    #expect(text("urup4") == "進")
}

/// 只更正過一次的打錯，照打時「沒有落單的字母鍵」也要能成詞就修（2026-12-14，本機紀錄放進常用詞 941 → 1026／1243）：
/// 開頭剛好是很短的英文字（a9␠ 想打「拍」，照打是「a哀」）、或開頭是打對的字後面多一個落單的鍵（2u33 想打「點」，照打是「底3」）。
/// 不成詞、或沒有更正過的照打。
@Test func personalTypoBehindValidReadingIsFixedInsideWord() {
    var personal = segmenter
    personal.typos = UserTypos(corrections: ["a9 ": ["q9 ": 1], "us04": ["su04": 1], "2u33": ["2u03": 1]])
    func typed(_ keys: String) -> String { personal.segment(keys).map(\.text).joined() }
    #expect(typed("a9 gk4") == "拍攝")
    #expect(typed("ej0 us04") == "觀念")
    #expect(typed("u 2u33") == "一點")
    // 單獨打、不成詞：照打。
    #expect(typed("2u33") == "底3")
    #expect(typed("us04") == text("us04"))
    // 真的英文不受影響。
    #expect(typed("a cup") == "a cup")
    #expect(typed("ji3m/4us") == text("ji3m/4us"))
    // 沒有更正紀錄的人不變。
    #expect(text("a9 gk4") != "拍攝")
}

/// 開頭多按一個數字（12.␠ 想打「都」）：重複更正過、和旁邊的字成詞、前面不是照打的數字才修（使用者 2026-12-14 決定）。
@Test func repeatedLeadingExtraDigitIsFixedInsideWord() {
    var personal = segmenter
    personal.typos = UserTypos(corrections: ["12. ": ["2. ": 2], "12k7": ["2k7": 1]])
    func typed(_ keys: String) -> String { personal.segment(keys).map(\.text).joined() }
    #expect(typed("12. g4") == "都是")
    // 前一個字的聲調鍵也是數字鍵，不算「前面是數字」。
    #expect(typed("vul312. g4") == "小都是")
    // 不成詞、前面是照打的數字：是在打數字。
    #expect(typed("12. ") == "1都")
    #expect(typed("112. g4") == "11都是")
    // 只更正過一次的不算。
    #expect(typed("12k7cj84") == "1的話")
    // 沒有紀錄的人不變。
    #expect(text("12. g4") == "1都是")
}
