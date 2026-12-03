import AppKit

/// TextKit 2は見えている範囲だけを組み、残りの高さは見積もりで済ませる。見積もりのままでは、スクロールするたびに文書の長さが変わり、組み直したときに見ている行もずれてしまうので、文書全体を組んでおく
/// 編集すると、TextKit 2は編集した位置より後ろのレイアウトをすべて無効にするので、そこから末尾までを組み直す
/// テキストコンテナは単純な長方形でないので、組み直すまでの見積もりは実際よりかなり短くなる
final class DocumentLayout {
    private static let slice: Duration = .milliseconds(4)
    /// 打鍵のたびに末尾まで組み直すと、長い文書では入力が重くなるので、手を止めるまで待つ
    static let typingDelay: Duration = .milliseconds(500)

    private let textView: NSTextView
    private let markdownHighlighter: MarkdownHighlighter
    /// まだ組んでいない範囲の先頭。組み終えるまで残し、途中で止めても次の要求で続きから組む
    private var start: Int?
    private var task: Task<Void, Never>?

    var isComplete: Bool {
        start == nil && !markdownHighlighter.hasPendingEdits
    }

    init(textView: NSTextView, markdownHighlighter: MarkdownHighlighter) {
        self.textView = textView
        self.markdownHighlighter = markdownHighlighter
    }

    func setNeedsLayout(from location: Int = 0, after delay: Duration = .zero) {
        if start == nil {
            holdLength()
        }
        start = min(start ?? location, location)
        task?.cancel()
        task = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            await self?.layout()
        }
    }

    /// 本文を変えると、組版の属性を付け直すときにレイアウトが無効になるので、付け直し終わるまで待つ。付け直すと、また要求される
    private func layout() async {
        while let offset = start {
            guard !Task.isCancelled, !markdownHighlighter.hasPendingEdits, !textView.inLiveResize else { return }
            start = layoutSlice(from: offset)
            if start != nil {
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        releaseLength()
    }

    /// 編集のあと、NSTextViewは見えている範囲を組み直す前に、カーソルが見えるようスクロールする。カーソルの位置を見積もりで測ると、文書の先頭のほうへ飛ぶので、先に組んでおく
    func layoutViewport() {
        guard let layoutManager = textView.textLayoutManager,
              let viewport = layoutManager.textViewportLayoutController.viewportRange
        else { return }
        layoutManager.ensureLayout(for: viewport)
    }

    /// 組み終えるまで、文書を見積もりで短くしない。縦書きでも、minSizeの高さが文書の長さになる
    private func holdLength() {
        let length = textView.layoutOrientation == .vertical ? textView.frame.width : textView.frame.height
        textView.minSize = NSSize(width: 0, height: length)
    }

    /// 縦書きでは文書の先頭が右端にあるので、文書の長さが変わると見ている行が左右に動く。見えている最初の段落の位置を保つ
    private func releaseLength() {
        let viewportController = textView.textLayoutManager?.textViewportLayoutController
        let anchor = viewportController?.viewportRange?.location
        let before = anchor.flatMap(position(of:))
        textView.minSize = .zero
        viewportController?.layoutViewport()
        guard let anchor, let before, let after = position(of: anchor),
              let clipView = textView.enclosingScrollView?.contentView
        else { return }
        var bounds = clipView.bounds
        bounds.origin.x += after.x - before.x
        bounds.origin.y += after.y - before.y
        let origin = clipView.constrainBoundsRect(bounds).origin
        guard origin != clipView.bounds.origin else { return }
        clipView.scroll(to: origin)
        textView.enclosingScrollView?.reflectScrolledClipView(clipView)
    }

    private func position(of location: any NSTextLocation) -> NSPoint? {
        guard let fragment = textView.textLayoutManager?.textLayoutFragment(for: location),
              let clipView = textView.enclosingScrollView?.contentView
        else { return nil }
        let origin = textView.textContainerOrigin
        let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
        return clipView.convert(frame, from: textView).origin
    }

    /// 末尾まで組んだらnilを、そうでなければ次に組む位置を返す
    private func layoutSlice(from offset: Int) -> Int? {
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let location = contentManager.location(layoutManager.documentRange.location, offsetBy: offset)
        else { return nil }
        let documentStart = layoutManager.documentRange.location
        let deadline = ContinuousClock.now + Self.slice
        var next: Int?
        layoutManager.enumerateTextLayoutFragments(from: location, options: [.ensuresLayout]) { fragment in
            guard ContinuousClock.now >= deadline else { return true }
            let fragmentOffset = contentManager.offset(from: documentStart, to: fragment.rangeInElement.location)
            // 1つの段落だけで時間を使い切っても、次は先へ進む
            guard fragmentOffset > offset else { return true }
            next = fragmentOffset
            return false
        }
        return next
    }
}
