import Cocoa

/// 選字窗：游標下方的直式清單，每列「編號 + 候選」。只負責顯示，選取邏輯在引擎的 `Composer`。
final class CandidatePanel: NSPanel {
    static let shared = CandidatePanel()

    private let stack = NSStackView()

    private init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let background = NSVisualEffectView()
        background.material = .menu
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 8
        background.layer?.masksToBounds = true
        contentView = background

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 5, bottom: 5, right: 5)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
        ])
    }

    override var canBecomeKey: Bool { false }

    /// - Parameter cursor: 組字游標在螢幕上的位置（左下角原點）。
    /// - Parameter cyclesWithTab: 列的是預測，反白的已經套用、按 Tab 換下一個；數字鍵不能選，所以不標數字。
    /// - Parameter focus: 游標移回組字區中間時，現在對著哪個字（見 `focusLine`）；放在清單最上面。
    func show(candidates: [String], highlighted: Int, cyclesWithTab: Bool = false, focus: NSAttributedString? = nil, near cursor: NSRect) {
        let rows: [NSView] = candidates.enumerated().map { index, candidate in
            CandidateRow(label: cyclesWithTab ? "⇥" : "\(index + 1)", text: candidate, isHighlighted: index == highlighted)
        }
        show((focus.map { [FocusRow(line: $0, hint: nil)] } ?? []) + rows, near: cursor)
    }

    /// 游標移回組字區中間、還沒開選字窗：只標出現在對著哪個字。
    /// 有些 app（LINE）不畫輸入法給的底線粗細與反白，組字區裡看不出游標在哪個字（使用者 2026-12-17）。
    func show(focus: NSAttributedString, near cursor: NSRect) {
        show([FocusRow(line: focus, hint: "↓ 選字　⌫ 刪掉")], near: cursor)
    }

    /// 組字區在游標附近的幾個字，正對著的那個字反白。
    static func focusLine(marked: String, focus: Range<Int>) -> NSAttributedString {
        let characters = Array(marked)
        let lower = max(focus.lowerBound - 5, 0), upper = min(focus.upperBound + 5, characters.count)
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.secondaryLabelColor]
        let line = NSMutableAttributedString(string: lower > 0 ? "…" : "", attributes: plain)
        line.append(NSAttributedString(string: String(characters[lower..<focus.lowerBound]), attributes: plain))
        line.append(NSAttributedString(string: String(characters[focus]), attributes: [
            .font: NSFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: NSColor.white,
            .backgroundColor: NSColor(white: isDark ? 0.42 : 0.25, alpha: 1),
        ]))
        line.append(NSAttributedString(string: String(characters[focus.upperBound..<upper]), attributes: plain))
        if upper < characters.count { line.append(NSAttributedString(string: "…", attributes: plain)) }
        return line
    }

    /// 預測提示：全部列出來，不反白，表示按 Tab 才會採用。標籤就是要按幾下 Tab：⇥、⇥⇥、⇥⇥⇥。
    static let maximumHints = 5
    func show(predictions: [String], near cursor: NSRect) {
        let rows: [NSView] = predictions.prefix(Self.maximumHints).enumerated().map { index, prediction in
            CandidateRow(label: String(repeating: "⇥", count: index + 1), text: prediction, isHighlighted: false, isHint: true)
        }
        show(rows, near: cursor)
    }

    private func show(_ rows: [NSView], near cursor: NSRect) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for row in rows {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -10).isActive = true
        }
        stack.layoutSubtreeIfNeeded()
        let size = stack.fittingSize

        // 預設放在游標下方；下方放不下就翻到上方，並且不超出螢幕左右。
        let screen = NSScreen.screens.first { $0.frame.contains(cursor.origin) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var origin = NSPoint(x: cursor.minX, y: cursor.minY - size.height - 4)
        if origin.y < visible.minY { origin.y = cursor.maxY + 4 }
        origin.x = max(visible.minX, min(origin.x, visible.maxX - size.width))
        setFrame(NSRect(origin: origin, size: size), display: true)
        orderFront(nil)
    }

    func hide() {
        orderOut(nil)
    }
}

/// 「現在對著哪個字」那一列。
private final class FocusRow: NSView {
    init(line: NSAttributedString, hint: String?) {
        super.init(frame: .zero)
        var views: [NSView] = [NSTextField(labelWithAttributedString: line)]
        if let hint {
            let label = NSTextField(labelWithString: hint)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            views.append(label)
        }
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 3, left: 8, bottom: 3, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

private final class CandidateRow: NSView {
    init(label: String, text: String, isHighlighted: Bool, isHint: Bool = false) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 5
        // 專案配色只有黑、灰、白（使用者 2026-11-18）：反白不跟系統強調色（藍色），用中性灰。
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = isHighlighted ? NSColor(white: isDark ? 0.42 : 0.25, alpha: 1).cgColor : nil

        let numberLabel = NSTextField(labelWithString: label)
        numberLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        numberLabel.textColor = isHighlighted ? NSColor.white.withAlphaComponent(0.8) : .secondaryLabelColor

        let textLabel = NSTextField(labelWithString: text)
        textLabel.font = .systemFont(ofSize: 18)
        textLabel.textColor = isHighlighted ? .white : isHint ? .secondaryLabelColor : .labelColor

        let row = NSStackView(views: [numberLabel, textLabel])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 3, left: 8, bottom: 3, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
