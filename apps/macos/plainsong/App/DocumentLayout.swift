import AppKit

/// TextKit 2は見えている範囲だけを組み、残りの高さは見積もりで済ませる。見積もりのままでは、スクロールするたびに文書の長さが変わり、組み直したときに見ている行もずれてしまうので、文書全体を組んでおく
/// 編集すると、TextKit 2は編集した位置より後ろのレイアウトをすべて無効にするので、そこから末尾までを組み直す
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
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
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
