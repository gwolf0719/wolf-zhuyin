import Foundation

/// 使用者在選字窗選過的字詞。同一個讀音下，最近選的排最前面，轉換時優先採用。
/// 是參考型別：所有輸入視窗共用同一份，在 A 視窗學到的，B 視窗馬上生效。
public final class UserPhrases: @unchecked Sendable {
    private let lock = NSLock()
    private var phrases: [String: [String]] = [:]
    private let file: JSONFile<[String: [String]]>
    /// 同一個讀音最多記這麼多個選擇。
    public static let maximumPerReading = 10

    /// - Parameter fileURL: 儲存位置（JSON）；nil 表示只放在記憶體（測試用）。
    public init(fileURL: URL? = nil) {
        file = JSONFile(url: fileURL)
        phrases = file.load() ?? [:]
    }

    /// 目前所有的選字紀錄（讀音 → 選過的字詞，最近的在前）。
    public var all: [String: [String]] { lock.withLock { phrases } }

    /// 刪掉一筆選字紀錄。
    public func remove(reading: String, text: String) {
        lock.withLock {
            phrases[reading]?.removeAll { $0 == text }
            if phrases[reading]?.isEmpty == true { phrases[reading] = nil }
        }
        file.save { [self] in lock.withLock { phrases } }
    }

    /// 等排定的寫入完成。
    public func flush() { file.flush() }

    /// 這個讀音下使用者選過的字詞，最近選的在前。
    public func texts(for reading: String) -> [String] {
        lock.withLock { phrases[reading] ?? [] }
    }

    /// 剛選的字詞在這段時間內一律照用（正在打同一個話題，剛改過的不該馬上又被改回去）；
    /// 過了之後，要蓋掉詞庫裡常見的同音詞就得有實際用量佐證，見 `Segmenter.learnedChoice`。
    public static let freshInterval: TimeInterval = 3600
    /// 每個讀音最近一次選字的時間。只放記憶體：重開輸入法後，舊的選擇都算「不是剛選的」。
    private var pickedAt: [String: Date] = [:]

    /// 這個讀音最近選的字詞是不是剛選的。
    public func isFresh(_ reading: String, now: Date = Date()) -> Bool {
        lock.withLock { pickedAt[reading].map { now.timeIntervalSince($0) < Self.freshInterval } ?? false }
    }

    public func learn(reading: String, text: String, at date: Date = Date()) {
        lock.withLock {
            pickedAt[reading] = date
            var texts = phrases[reading] ?? []
            texts.removeAll { $0 == text }
            texts.insert(text, at: 0)
            phrases[reading] = Array(texts.prefix(Self.maximumPerReading))
        }
        file.save { [self] in lock.withLock { phrases } }
    }
}
