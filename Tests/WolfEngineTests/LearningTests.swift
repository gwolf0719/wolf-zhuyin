import Foundation
import Testing
@testable import WolfEngine

/// 學習紀錄不可以把原本選對的常用詞改壞（2026-12-17：17129 筆正確輸入裡 353 筆被改錯，
/// 醫生→一聲、開心→開新、立刻→力克、可惜→可習）。
private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let segmenter = Segmenter(lexicon: try! Lexicon(contentsOf: root.appendingPathComponent("Data/mcbopomofo/data.txt")))

private func text(_ keys: String, _ segmenter: Segmenter) -> String {
    segmenter.segment(keys).map(\.text).joined()
}

/// 很久以前選過一次的兩字組合，不蓋掉詞庫裡常見的同音詞；剛選的照用。
@Test func stalePickDoesNotOverrideCommonWord() {
    var learning = segmenter
    let phrases = UserPhrases()
    learning.userPhrases = phrases
    phrases.learn(reading: "ㄧ-ㄕㄥ", text: "一聲", at: .distantPast)
    phrases.learn(reading: "ㄎㄞ-ㄒㄧㄣ", text: "開新", at: .distantPast)
    #expect(text("u g/ ", learning) == "醫生")
    #expect(text("d9 vup ", learning) == "開心")
    // 沒被採用的仍排在選字窗第二個。
    #expect(learning.candidates("d9 vup ").prefix(2).map(\.text) == ["開心", "開新"])
    // 剛選的：照用。
    phrases.learn(reading: "ㄎㄞ-ㄒㄧㄣ", text: "開新")
    #expect(text("d9 vup ", learning) == "開新")
}

/// 選過的詞和詞庫的同音詞，使用者實際常用哪個就用哪個。
@Test func usageDecidesBetweenPickAndLexicon() {
    var learning = segmenter
    let phrases = UserPhrases(), history = UserHistory()
    learning.userPhrases = phrases
    learning.history = history
    phrases.learn(reading: "ㄈㄣ-ㄓ", text: "分支", at: .distantPast)
    phrases.learn(reading: "ㄨㄛˇ-ㄕˋ", text: "我試", at: .distantPast)
    #expect(text("zp 5 ", segmenter) == "分之")
    #expect(text("zp 5 ", learning) == "分之")
    for _ in 0..<2 {
        history.record(["分支"])
        history.record(["我", "是"])
    }
    #expect(text("zp 5 ", learning) == "分支")
    #expect(text("ji3g4", learning) == "我是")
}

/// 選過的單字：實際常用詞庫那個字時，不讓只選過一次的字搶走（貓在睡覺 → 貓再睡覺）。
@Test func stalePickedCharacterYieldsToTheOneActuallyUsed() {
    var learning = segmenter
    let phrases = UserPhrases(), history = UserHistory()
    learning.userPhrases = phrases
    learning.history = history
    phrases.learn(reading: "ㄗㄞˋ", text: "再", at: .distantPast)
    for _ in 0..<3 { history.record(["他", "在", "家"]) }
    #expect(text("al y94gjo4rul4", learning) == "貓在睡覺")
}

/// 詞庫沒有的兩字組合（力＋的）分數不高過旁邊真正的詞。
@Test func learnedPairDoesNotBreakNeighbouringWord() {
    var learning = segmenter
    let phrases = UserPhrases()
    learning.userPhrases = phrases
    phrases.learn(reading: "ㄌㄧˋ-ㄉㄜ˙", text: "力的")
    #expect(text("1u04xu42k7g/ cji6", learning) == "便利的生活")
}

/// 用詞紀錄：句首常打的單字、常打的單字搭配，不把完整的詞拆開。
@Test func historyDoesNotSplitWholeWords() {
    var learning = segmenter
    let history = UserHistory()
    learning.history = history
    for _ in 0..<20 {
        history.record(["可"])
        history.record(["全", "不"])
        history.record(["全部"])
    }
    #expect(text("dk3vu6", learning) == "可惜")
    #expect(text("fm061j4", learning) == "全部")
}

/// 「第」接數字：第2次不是「地2次」；後面不是數字時不受影響。
@Test func ordinalBeforeDigit() {
    #expect(text("2u42h4hk4g4", segmenter) == "第2次測試")
    #expect(text("2u4z; ", segmenter) == "地方")
}
