import AppKit
@testable import Plainsong
import Testing

@Suite
struct DocumentLayoutTests {
    @Test
    func layoutsWholeDocumentAfterReplacingText() async {
        // 段落の長さがそろっていると、見積もりが実際の高さと一致してしまう
        let text = (0 ..< 2000).map { String(repeating: "あいうえお、", count: $0 % 40) + "\n" }.joined()
        let editor = EditorWindowController(text: "", settings: EditorSettings())
        editor.replaceText(text)
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        let height = editor.textView.frame.height
        for location in [(text as NSString).length / 2, (text as NSString).length] {
            editor.textView.scrollRangeToVisible(NSRange(location: location, length: 0))
            editor.layoutManager.textViewportLayoutController.layoutViewport()
            #expect(editor.textView.frame.height == height)
        }
    }
}
