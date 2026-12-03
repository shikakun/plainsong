import AppKit
@testable import Plainsong
import Testing

@Suite
struct DocumentLayoutTests {
    /// 段落の長さがそろっていると、見積もりが実際の高さと一致し、不具合があっても気づけない
    private static let unevenText = (0 ..< 200).map { String(repeating: "あいうえお、", count: $0 % 40) + "\n" }.joined()

    private func makeEditor(
        _ text: String,
        orientation: EditorSettings.Orientation = .horizontal
    ) async throws -> EditorWindowController {
        var settings = EditorSettings()
        settings.orientation = orientation
        let editor = EditorWindowController(text: text, settings: settings)
        try await waitForLayout(of: editor)
        return editor
    }

    private func waitForLayout(of editor: EditorWindowController) async throws {
        for _ in 0 ..< 300 where !editor.documentLayout.isComplete {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(editor.documentLayout.isComplete)
    }

    private func expectHeightKeptWhileScrolling(_ editor: EditorWindowController) {
        let height = editor.textView.frame.height
        let length = editor.textView.string.utf16.count
        for location in [0, length * 3 / 4, length] {
            editor.textView.scrollRangeToVisible(NSRange(location: location, length: 0))
            editor.layoutManager.textViewportLayoutController.layoutViewport()
            #expect(editor.textView.frame.height == height)
        }
    }

    @Test
    func keepsHeightAfterReplacingText() async throws {
        let editor = try await makeEditor("")
        editor.replaceText(Self.unevenText)
        try await waitForLayout(of: editor)
        expectHeightKeptWhileScrolling(editor)
    }

    @Test
    func keepsHeightAfterTypingInTheMiddle() async throws {
        let editor = try await makeEditor(Self.unevenText)
        let middle = (Self.unevenText as NSString).length / 2
        editor.textView.setSelectedRange(NSRange(location: middle, length: 0))
        editor.textView.scrollRangeToVisible(editor.textView.selectedRange())
        editor.textView.insertText("か", replacementRange: editor.textView.selectedRange())
        try await waitForLayout(of: editor)
        expectHeightKeptWhileScrolling(editor)
    }

    /// 開くとカーソルは末尾にある
    @Test(arguments: [EditorSettings.Orientation.horizontal, .vertical])
    func opensWithTextEndAtVisibleEdge(orientation: EditorSettings.Orientation) async throws {
        let editor = try await makeEditor(
            String(repeating: "あいうえお、かきくけこ。\n", count: 40),
            orientation: orientation
        )
        let clipView = editor.scrollView.contentView
        let insets = clipView.contentInsets
        let last = try visibleBand(of: editor, first: false)
        if orientation == .vertical {
            #expect(abs(last.minX - insets.left) <= last.width)
        } else {
            #expect(abs(last.maxY - (clipView.bounds.height - insets.bottom)) <= last.height)
        }
    }

    @Test(arguments: [EditorSettings.Orientation.horizontal, .vertical])
    func scrollsLastLineToFirstLinePosition(orientation: EditorSettings.Orientation) async throws {
        let editor = try await makeEditor(
            String(repeating: "あいうえお、かきくけこ。\n", count: 100),
            orientation: orientation
        )
        let clipView = editor.scrollView.contentView
        func scroll(by distance: CGFloat) {
            var bounds = clipView.bounds
            bounds.origin = orientation == .vertical ? NSPoint(x: -distance, y: 0) : NSPoint(x: 0, y: distance)
            clipView.scroll(to: clipView.constrainBoundsRect(bounds).origin)
            editor.layoutManager.textViewportLayoutController.layoutViewport()
        }
        scroll(by: -1e7)
        let first = try visibleBand(of: editor, first: true)
        let firstInView = try band(of: editor, first: true)
        scroll(by: 1e7)
        let last = try visibleBand(of: editor, first: false)
        #expect(firstInView.minY < firstInView.height)
        #expect(abs(last.minX - first.minX) <= 1)
        #expect(abs(last.minY - first.minY) <= 1)
    }

    /// テキストビューの座標での、最初か最後の行の帯
    private func band(of editor: EditorWindowController, first: Bool) throws -> NSRect {
        let layoutManager = editor.layoutManager
        var bands: [NSRect] = []
        layoutManager.enumerateTextSegments(in: layoutManager.documentRange, type: .standard) { _, frame, _, _ in
            bands.append(frame)
            return true
        }
        let band = try #require(first ? bands.first : bands.last)
        let origin = editor.textView.textContainerOrigin
        return band.offsetBy(dx: origin.x, dy: origin.y)
    }

    /// 見えている範囲の左上から測った、最初か最後の行の帯
    private func visibleBand(of editor: EditorWindowController, first: Bool) throws -> NSRect {
        let clipView = editor.scrollView.contentView
        let visible = try clipView.convert(band(of: editor, first: first), from: editor.textView)
        return visible.offsetBy(dx: -clipView.bounds.minX, dy: -clipView.bounds.minY)
    }
}
