import AppKit

/// 行末に句読点をぶら下げるため、行ごとに幅を渡す。TextKitは渡した幅に入るだけの字を組み、行頭に置けない字は前の字と一緒に次の行へ送る
/// NSTextViewはカーソルと選択範囲をテキストコンテナの内側に切り詰めて描くので、コンテナはぶら下げる余地の分だけ行より長くする
final nonisolated class EditorTextContainer: NSTextContainer {
    private static let hangingEms: CGFloat = 1.25

    private struct Measurement {
        let range: NSRange
        let editCount: Int?
        let orientation: NSLayoutManager.TextLayoutOrientation
        let typesetter: CTTypesetter
        let text: NSString

        /// 編集を数えられないコンテンツストレージでは、使い回さない
        func isCurrent(
            for range: NSRange,
            editCount: Int?,
            orientation: NSLayoutManager.TextLayoutOrientation
        ) -> Bool {
            editCount != nil && self.editCount == editCount && self.range == range && self.orientation == orientation
        }
    }

    private var measurement: Measurement?

    /// 原稿用紙では、行の字数を`ManuscriptPaper`で決める
    var paper: ManuscriptPaper?

    var hangsPunctuation = true {
        didSet { fitSize() }
    }

    var cellWidth: CGFloat = 0 {
        didSet { fitSize() }
    }

    /// 版面の行の長さ。ぶら下げた字だけがここからはみ出す
    var lineLength: CGFloat = 0 {
        didSet { fitSize() }
    }

    private func fitSize() {
        let width = lineLength + (hangsPunctuation ? cellWidth * Self.hangingEms : 0)
        if size.width != width {
            size = NSSize(width: width, height: size.height)
        }
    }

    /// 単純な長方形のコンテナには、TextKitは行ごとの幅を尋ねない
    override var isSimpleRectangularTextContainer: Bool {
        false
    }

    override func lineFragmentRect(
        forProposedRect proposedRect: CGRect,
        at characterIndex: Int,
        writingDirection: NSWritingDirection,
        remaining: UnsafeMutablePointer<CGRect>?
    ) -> CGRect {
        var rect = super.lineFragmentRect(
            forProposedRect: proposedRect,
            at: characterIndex,
            writingDirection: writingDirection,
            remaining: remaining
        )
        rect.size.width = lineLength
        guard let storage = (textLayoutManager?.textContentManager as? NSTextContentStorage)?.textStorage
        else { return rect }
        if let paper {
            let cells = paper.cells(ofLineAt: characterIndex, in: storage.mutableString)
            if cells > 0 {
                // 丸め誤差で最後の字が次の行に送られないよう、次の字が入らない範囲で余裕を持たせる
                rect.size.width = (CGFloat(cells) + 0.25) * cellWidth
            }
        } else if hangsPunctuation, let width = hangingWidth(ofLineAt: characterIndex, in: storage, width: lineLength) {
            rect.size.width = width
        }
        return rect
    }

    /// 行に入るだけの字を入れ、あふれた字をぶら下げられるなら、その字まで入る幅を返す
    private func hangingWidth(ofLineAt location: Int, in storage: NSTextStorage, width: CGFloat) -> CGFloat? {
        let string = storage.mutableString
        guard location < string.length else { return nil }
        var paragraphStart = 0
        var contentsEnd = 0
        string.getLineStart(
            &paragraphStart,
            end: nil,
            contentsEnd: &contentsEnd,
            for: NSRange(location: location, length: 0)
        )
        let canHang = (location ..< contentsEnd).contains {
            LineBreakRules.canHang(Unicode.Scalar(string.character(at: $0)), before: nil)
        }
        guard canHang else { return nil }
        let indent = indent(ofLineAt: location, in: storage)
        let measurement = measurement(of: NSRange(paragraphStart ..< contentsEnd), in: storage)
        let typesetter = measurement.typesetter
        let text = measurement.text
        let start = location - measurement.range.location
        let fitting = CTTypesetterSuggestClusterBreakWithOffset(
            typesetter,
            start,
            Double(width - indent),
            Double(indent)
        )
        let end = start + fitting
        guard fitting > 0, end < text.length else { return nil }
        let hanging = text.rangeOfComposedCharacterSequence(at: end)
        let next = NSMaxRange(hanging) < text.length ? Unicode.Scalar(text.character(at: NSMaxRange(hanging))) : nil
        guard LineBreakRules.canHang(Unicode.Scalar(text.character(at: end)), before: next) else { return nil }
        let hung = CTTypesetterCreateLineWithOffset(
            typesetter,
            CFRange(location: start, length: NSMaxRange(hanging) - start),
            Double(indent)
        )
        // 丸め誤差でぶら下げた字が次の行に送られないよう、次の字が入らない範囲で余裕を持たせる
        return indent + CGFloat(CTLineGetTypographicBounds(hung, nil, nil, nil)) + 0.5
    }

    /// `CTTypesetter`は作るたびに代替フォントを探し、組版の時間の半分ほどを占めるので、行ごとに作らず改行までの段落ごとに作って使い回す
    private func measurement(of range: NSRange, in storage: NSTextStorage) -> Measurement {
        let editCount = (textLayoutManager?.textContentManager as? TrailingNewlineContentStorage)?.editCount
        if let measurement, measurement.isCurrent(for: range, editCount: editCount, orientation: layoutOrientation) {
            return measurement
        }
        let paragraph = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        // 縦書きのTextKitは縦の字形で組み、句読点などの字送りが横書きと変わるので、測るときも縦の字形にする
        if layoutOrientation == .vertical {
            paragraph.addAttribute(.verticalGlyphForm, value: 1, range: NSRange(location: 0, length: paragraph.length))
        }
        let measurement = Measurement(
            range: range,
            editCount: editCount,
            orientation: layoutOrientation,
            typesetter: CTTypesetterCreateWithAttributedString(paragraph),
            text: paragraph.string as NSString
        )
        self.measurement = measurement
        return measurement
    }

    /// 1行目の字下げは、`ParagraphIndentRules`が段落によって外す
    private func indent(ofLineAt location: Int, in storage: NSTextStorage) -> CGFloat {
        guard let style = storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
        else { return 0 }
        let startsParagraph = location == 0
            || LineBreakRules.isParagraphBreak(storage.mutableString.character(at: location - 1))
        guard startsParagraph else { return style.headIndent }
        return ParagraphIndentRules.indents(paragraphAt: location, in: storage) ? style.firstLineHeadIndent : 0
    }
}
