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

    @Test(arguments: [EditorSettings.Orientation.horizontal, .vertical])
    func scrollsLastLineToFirstLinePosition(orientation: EditorSettings.Orientation) async throws {
        var settings = EditorSettings()
        settings.orientation = orientation
        let editor = EditorWindowController(
            text: String(repeating: "あいうえお、かきくけこ。\n", count: 100),
            settings: settings
        )
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        let clipView = editor.scrollView.contentView
        let layoutManager = editor.layoutManager
        func scrollToEdge(_ distance: CGFloat) throws -> (inView: NSRect, visible: NSRect) {
            var bounds = clipView.bounds
            bounds.origin = orientation == .vertical ? NSPoint(x: -distance, y: 0) : NSPoint(x: 0, y: distance)
            clipView.scroll(to: clipView.constrainBoundsRect(bounds).origin)
            layoutManager.textViewportLayoutController.layoutViewport()
            var bands: [NSRect] = []
            layoutManager.enumerateTextSegments(in: layoutManager.documentRange, type: .standard) { _, frame, _, _ in
                bands.append(frame)
                return true
            }
            let band = try #require(distance < 0 ? bands.first : bands.last)
            let origin = editor.textView.textContainerOrigin
            let inView = band.offsetBy(dx: origin.x, dy: origin.y)
            let visible = clipView.convert(inView, from: editor.textView)
            return (inView, visible.offsetBy(dx: -clipView.bounds.minX, dy: -clipView.bounds.minY))
        }
        let first = try scrollToEdge(-1e7)
        let last = try scrollToEdge(1e7)
        #expect(first.inView.minY < first.inView.height)
        #expect(abs(last.visible.minX - first.visible.minX) <= 1)
        #expect(abs(last.visible.minY - first.visible.minY) <= 1)
    }
}
