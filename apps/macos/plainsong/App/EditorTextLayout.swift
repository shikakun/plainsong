import AppKit

/// 縦書きは右の列から読むので、クリップビューの幅が変わっても右端を保つ。NSClipViewは原点を保つので、左端が残って右の列が見切れる
final class EditorClipView: NSClipView {
    override func setFrameSize(_ newSize: NSSize) {
        let rightEdge = bounds.maxX
        super.setFrameSize(newSize)
        guard (documentView as? NSTextView)?.layoutOrientation == .vertical else { return }
        var bounds = bounds
        bounds.origin.x = rightEdge - bounds.width
        scroll(to: constrainBoundsRect(bounds).origin)
        enclosingScrollView?.reflectScrolledClipView(self)
    }
}

/// 最後の段落を消して空の行が残ると、TextKit 2はその行に行間を足さずに組むので、組み直させる
final nonisolated class TrailingNewlineContentStorage: NSTextContentStorage {
    /// テキストコンテナは、段落を測った結果をこれが変わるまで使い回す
    private(set) var editCount = 0

    override func processEditing(
        for textStorage: NSTextStorage,
        edited editMask: NSTextStorageEditActions,
        range newCharRange: NSRange,
        changeInLength delta: Int,
        invalidatedRange invalidatedCharRange: NSRange
    ) {
        editCount += 1
        super.processEditing(
            for: textStorage,
            edited: editMask,
            range: newCharRange,
            changeInLength: delta,
            invalidatedRange: invalidatedCharRange
        )
        let string = textStorage.mutableString
        guard editMask.contains(.editedCharacters),
              NSMaxRange(newCharRange) == string.length,
              string.length > 0,
              string.character(at: string.length - 1) == 0x0A,
              let newline = location(documentRange.endLocation, offsetBy: -1),
              let range = NSTextRange(location: newline, end: documentRange.endLocation)
        else { return }
        textLayoutManagers.forEach { $0.invalidateLayout(for: range) }
    }
}

/// 行間を足すと、TextKit 2はカーソルと選択範囲を行間の分だけ文字の上に伸ばすので、文字1行分の高さに縮める
/// 行の高さを固定すると、ベースラインは欧文フォントのディセントで決まり、和文の字面が帯の中心からずれるので、帯を字面の中心に合わせる
final nonisolated class LineHeightSegmentLayoutManager: NSTextLayoutManager {
    /// 帯は行の外へ少しはみ出す。テキストビューの外には描けないので、先頭と末尾の行の分をテキストコンテナで空ける
    static let bandOverhang: CGFloat = 2

    var lineHeight: CGFloat = 0
    /// 和文の字面の中心の、ベースラインからの高さ
    var japaneseMiddle: CGFloat = 0

    /// 縦書きでは、行の中心がglyphOriginの高さにくる。空の行は、行間を文字の上に分けず行の高さに含めて組むので、下端から求める
    /// 横書きでは、同じ計算でベースラインの位置になる
    func verticalMiddle(of line: NSTextLineFragment, in bounds: CGRect, isEmpty: Bool) -> CGFloat {
        (isEmpty ? bounds.maxY - lineHeight : bounds.minY) + line.glyphOrigin.y
    }

    /// 字面の中心。カーソルの帯の中心と同じ位置になる
    func textMiddle(of line: NSTextLineFragment, in bounds: CGRect) -> CGFloat {
        let characters = line.attributedString.attributedSubstring(from: line.characterRange).string
        return verticalMiddle(of: line, in: bounds, isEmpty: characters.allSatisfy(\.isNewline))
            - (textContainer?.layoutOrientation == .vertical ? 0 : japaneseMiddle)
    }

    override func enumerateTextSegments(
        in textRange: NSTextRange,
        type: NSTextLayoutManager.SegmentType,
        options: NSTextLayoutManager.SegmentOptions = [],
        using block: (NSTextRange?, CGRect, CGFloat, NSTextContainer) -> Bool
    ) {
        guard type == .standard || type == .selection else {
            super.enumerateTextSegments(in: textRange, type: type, options: options, using: block)
            return
        }
        let lineLength = type == .selection && !textRange.isEmpty
            ? (textContainer as? EditorTextContainer)?.lineLength
            : nil
        let glyphs = lineLength == nil ? [] : glyphFrames(in: textRange, options: options)
        let segmentOptions = options.subtracting(.rangeNotRequired)
        super.enumerateTextSegments(
            in: textRange,
            type: type,
            options: segmentOptions
        ) { range, frame, baseline, container in
            let position = baselinePosition(of: frame, near: range?.location) ?? frame.minY + baseline
            let middle = position - (container.layoutOrientation == .vertical ? 0 : japaneseMiddle)
            var band = frame
            band.size.height -= max(frame.height - lineHeight, 0)
            // 帯の端がにじまないよう、TextKitが組む行の位置と同じく整数にする
            band.origin.y = (middle - band.height / 2).rounded()
            // 次の行へ続く選択範囲の帯はテキストコンテナの端まで伸び、ぶら下げる余地にかかるので、版面の端か、はみ出した字の端で止める
            if let lineLength, band.maxX > lineLength {
                let glyphEnd = glyphs.filter { frame.minY <= $0.midY && $0.midY <= frame.maxY }.map(\.maxX).max()
                band.size.width = max(max(lineLength, glyphEnd ?? 0) - band.minX, 0)
            }
            return block(range, band, position - band.minY, container)
        }
    }

    private func glyphFrames(in textRange: NSTextRange, options: NSTextLayoutManager.SegmentOptions) -> [CGRect] {
        var frames: [CGRect] = []
        let options = options.intersection([.rangeNotRequired, .upstreamAffinity])
        super.enumerateTextSegments(in: textRange, type: .standard, options: options) { _, frame, _, _ in
            frames.append(frame)
            return true
        }
        return frames
    }

    /// 座標で探すと、TextKit 2は打鍵のたびに文書の先頭からレイアウトを確かめるので、まず位置で探す。行末のカーソルは次の段落の位置を指すことがあるので、座標が段落に入らなければ座標で探す
    /// 空の文書にはレイアウトフラグメントがない
    private func baselinePosition(of frame: CGRect, near location: (any NSTextLocation)?) -> CGFloat? {
        let bottom = frame.maxY - 1
        let candidate = location.flatMap { location -> NSTextLayoutFragment? in
            guard let fragment = textLayoutFragment(for: location),
                  fragment.layoutFragmentFrame.minY <= bottom, bottom < fragment.layoutFragmentFrame.maxY
            else { return nil }
            return fragment
        }
        guard let fragment = candidate ?? textLayoutFragment(for: CGPoint(x: frame.midX, y: bottom)),
              let paragraph = fragment.textElement as? NSTextParagraph
        else { return nil }
        let top = fragment.layoutFragmentFrame.minY
        guard let line = fragment.textLineFragments.last(where: { top + $0.typographicBounds.minY <= bottom })
        else { return nil }
        let isEmpty = paragraph.attributedString.string.allSatisfy(\.isNewline)
        return verticalMiddle(of: line, in: line.typographicBounds, isEmpty: isEmpty) + top
    }
}

/// 組むときの段落だけを差し替え、本文の属性は書き換えない
/// 状態を持たないので、どのウィンドウも1つを使い回す。コンテンツストレージはデリゲートを弱参照で持つが、共有のインスタンスなので解放されない
final nonisolated class ParagraphIndentRules: NSObject, NSTextContentStorageDelegate, Sendable {
    static let shared = ParagraphIndentRules()

    /// JLREQの始め括弧類から、欧文の括弧と引用符を除いたもの
    private static let openingBrackets = Set("「『（〔［｛〈《【〘〖〝｟⦅".utf16)

    /// 空白で始まる段落は、自分で字下げしたものとして二重に下げない
    static func indents(paragraphStartingWith character: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(character) else { return true }
        return !openingBrackets.contains(character) && !CharacterSet.whitespaces.contains(scalar)
    }

    static func indents(paragraphAt location: Int, in storage: NSTextStorage) -> Bool {
        let style = storage.attribute(.markdownStyle, at: location, effectiveRange: nil) as? Int ?? 0
        return indents(paragraphStartingWith: storage.mutableString.character(at: location))
            && !MarkdownSyntax.Style(rawValue: style).contains(.unindented)
    }

    func textContentStorage(
        _ textContentStorage: NSTextContentStorage,
        textParagraphWith range: NSRange
    ) -> NSTextParagraph? {
        guard let storage = textContentStorage.textStorage,
              range.length > 0,
              !Self.indents(paragraphAt: range.location, in: storage),
              let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
              as? NSParagraphStyle,
              style.firstLineHeadIndent > 0,
              let flush = style.mutableCopy() as? NSMutableParagraphStyle
        else { return nil }
        flush.firstLineHeadIndent = 0
        let paragraph = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        paragraph.addAttribute(.paragraphStyle, value: flush, range: NSRange(location: 0, length: paragraph.length))
        return NSTextParagraph(attributedString: paragraph)
    }
}

extension EditorWindowController {
    /// TextKit 2が組む、行間を含まない1行の高さを求める
    private static let metrics = NSLayoutManager()

    /// 明朝体の欧文は文字サイズによって行の高さが1ptずれるので、フォントを切り替えても行送りが変わらないようゴシック体の高さに揃える
    static func lineHeight(of settings: EditorSettings) -> CGFloat {
        metrics.defaultLineHeight(for: EditorSettings.FontFamily.sansSerif.font(ofSize: settings.fontSize))
    }

    /// scrollableTextView()ではレイアウトマネージャーを差し替えられないので、同じ構成を自分で組む
    static func makeTextView() -> (EditorTextView, LineHeightSegmentLayoutManager) {
        let layoutManager = LineHeightSegmentLayoutManager()
        let contentStorage = TrailingNewlineContentStorage()
        contentStorage.addTextLayoutManager(layoutManager)
        contentStorage.delegate = ParagraphIndentRules.shared
        let container = EditorTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        layoutManager.textContainer = container
        let textView = EditorTextView(frame: .zero, textContainer: container)
        textView.autoresizingMask = [.width, .height]
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        return (textView, layoutManager)
    }

    /// 見えている範囲の編集は打鍵なので、手を止めてから組む。見えている範囲はNSTextViewが組む
    func didProcessEdits(_ range: NSRange) {
        typesetter.typeset(range)
        let viewport = layoutManager.textViewportLayoutController.viewportRange
        let isTyping = layoutManager.textRange(for: range).map { viewport?.contains($0) == true } ?? false
        documentLayout.setNeedsLayout(from: range.location, after: isTyping ? DocumentLayout.typingDelay : .zero)
    }

    /// 開いたときや組み方を変えたときは、まだ文書全体を組んでおらず、カーソルの位置を見積もりでしか測れないので、NSTextViewの既定どおり中央までスクロールする
    /// 末尾の余白に入ると、短い文書でも先頭が隠れるので、本文の末尾が見える位置で止める
    func scrollSelectionToVisible() {
        textView.scrollRangeToCenterIfNeeded(textView.selectedRange())
        let clipView = scrollView.contentView
        let insets = clipView.contentInsets
        var bounds = clipView.bounds
        if textView.layoutOrientation == .vertical {
            bounds.origin.x = max(bounds.origin.x, textView.endSpace - insets.left)
        } else {
            let textEnd = textView.frame.height - textView.endSpace
            bounds.origin.y = min(bounds.origin.y, textEnd + insets.bottom - bounds.height)
        }
        let origin = clipView.constrainBoundsRect(bounds).origin
        guard origin != clipView.bounds.origin else { return }
        clipView.scroll(to: origin)
        scrollView.reflectScrolledClipView(clipView)
    }
}

/// 縦書きでは座標系ごと回転するため、テキストビューの中では横書きと同じように、行はy方向に進む
final class EditorTextView: NSTextView {
    private(set) var endSpace: CGFloat = 0

    /// NSTextViewは、カーソルが見えている範囲の外に出ると中央までスクロールするので、書いている行が大きく動いて見失いやすい。打鍵や矢印キーで少し出ただけなら、端に見えるところまでだけスクロールする
    override func scrollRangeToVisible(_ range: NSRange) {
        guard range.length == 0, let caret = insertionPointFrame(at: range.location),
              let clipView = enclosingScrollView?.contentView
        else { return super.scrollRangeToVisible(range) }
        let target = clipView.convert(caret, from: self)
        let insets = clipView.contentInsets
        let visible = NSRect(
            x: clipView.bounds.minX + insets.left,
            y: clipView.bounds.minY + insets.top,
            width: clipView.bounds.width - insets.left - insets.right,
            height: clipView.bounds.height - insets.top - insets.bottom
        )
        let dx = Self.overflow(from: target.minX, to: target.maxX, beyond: visible.minX, and: visible.maxX)
        let dy = Self.overflow(from: target.minY, to: target.maxY, beyond: visible.minY, and: visible.maxY)
        guard abs(dx) <= visible.width, abs(dy) <= visible.height else {
            return super.scrollRangeToVisible(range)
        }
        let origin = clipView.constrainBoundsRect(clipView.bounds.offsetBy(dx: dx, dy: dy)).origin
        guard origin != clipView.bounds.origin else { return }
        clipView.scroll(to: origin)
        enclosingScrollView?.reflectScrolledClipView(clipView)
    }

    func scrollRangeToCenterIfNeeded(_ range: NSRange) {
        super.scrollRangeToVisible(range)
    }

    /// カーソルの位置だけを組むと、TextKit 2は前の段落からの位置を見積もりで決めてずれるので、見えている範囲から組む
    private func insertionPointFrame(at location: Int) -> NSRect? {
        guard let layoutManager = textLayoutManager,
              let range = layoutManager.textRange(for: NSRange(location: location, length: 0))
        else { return nil }
        let viewport = layoutManager.textViewportLayoutController.viewportRange
        layoutManager.ensureLayout(for: viewport?.union(range) ?? range)
        var frame: NSRect?
        layoutManager.enumerateTextSegments(in: range, type: .standard, options: .rangeNotRequired) { _, rect, _, _ in
            frame = rect
            return false
        }
        return frame?.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    private static func overflow(
        from start: CGFloat,
        to end: CGFloat,
        beyond lower: CGFloat,
        and upper: CGFloat
    ) -> CGFloat {
        if end > upper {
            return end - upper
        }
        if start < lower {
            return start - lower
        }
        return 0
    }

    /// textContainerInsetは文書の先頭と末尾に同じ余白を空けるので、半分ずつ両側に足したうえで原点を先頭の側へ戻し、末尾にまとめる
    override var textContainerOrigin: NSPoint {
        let origin = super.textContainerOrigin
        return NSPoint(x: origin.x, y: origin.y - endSpace / 2)
    }

    /// textContainerInsetは行頭と行末に同じ幅しか空けられないので、行末の余白は行の長さで決める
    /// 縦書きでもテキストコンテナの幅が行の長さになるので、clipLengthには行に使える高さを渡す
    /// ウィンドウの大きさを変えているあいだは何度も呼ばれるので、変わったときだけ渡す
    func setInsets(leading: CGFloat, trailing: CGFloat, clipLength: CGFloat, endSpace: CGFloat) {
        guard let textContainer = textContainer as? EditorTextContainer else { return }
        textContainer.lineLength = max(clipLength - leading - trailing, 0)
        // NSTextViewは原点を整数に丸めるので、半分の量に端数があると本文の位置がずれる
        let half = (endSpace / 2).rounded(.down)
        let inset = NSSize(width: leading, height: LineHeightSegmentLayoutManager.bandOverhang + half)
        guard textContainerInset != inset else { return }
        self.endSpace = half * 2
        textContainerInset = inset
    }
}

extension NSTextView {
    var nonEmptySelectedRanges: [NSRange] {
        selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
    }

    /// 変換中に本文を書き換えると、入力メソッドが変換している範囲と本文が食い違うので、先に変換を取り消す
    func discardMarkedTextIfNeeded() {
        if hasMarkedText() {
            inputContext?.discardMarkedText()
        }
    }
}
