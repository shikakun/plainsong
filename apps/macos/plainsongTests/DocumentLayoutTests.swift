import AppKit
@testable import Plainsong
import Testing

@Suite
struct DocumentLayoutTests {
    /// 段落の長さがそろっていると、見積もりが実際の高さと一致し、不具合があっても気づけない
    private static let unevenText = (0 ..< 200).map { String(repeating: "あいうえお、", count: $0 % 40) + "\n" }.joined()
    private static let middleParagraph = (0 ..< 100).reduce(0) { location, _ in
        NSMaxRange((unevenText as NSString).lineRange(for: NSRange(location: location, length: 0)))
    }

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

    @Test(arguments: [EditorSettings.Orientation.horizontal, .vertical])
    func keepsPrecedingLinesWhileInsertingNewlines(orientation: EditorSettings.Orientation) async throws {
        let editor = try await makeEditor(Self.unevenText, orientation: orientation)
        editor.textView.setSelectedRange(NSRange(location: Self.middleParagraph, length: 0))
        editor.textView.scrollRangeToVisible(editor.textView.selectedRange())
        editor.layoutManager.textViewportLayoutController.layoutViewport()
        let preceding = NSRange(location: Self.middleParagraph - 2, length: 1)
        let before = try visibleFrame(of: preceding, in: editor)
        for _ in 0 ..< 3 {
            editor.textView.insertNewline(nil)
            // 打鍵のあいだに、NSTextViewは見えている範囲を組み直す
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(try visibleFrame(of: preceding, in: editor) == before)
        try await waitForLayout(of: editor)
        #expect(try visibleFrame(of: preceding, in: editor) == before)
    }

    @Test(arguments: [
        (EditorSettings.Orientation.horizontal, #selector(NSResponder.insertNewline(_:))),
        (.vertical, #selector(NSResponder.insertNewline(_:))),
        (.horizontal, #selector(NSResponder.moveDown(_:))),
    ])
    func keepsInsertionPointAtVisibleEdge(orientation: EditorSettings.Orientation, command: Selector) async throws {
        let editor = try await makeEditor(Self.unevenText, orientation: orientation)
        editor.textView.setSelectedRange(NSRange(location: Self.middleParagraph, length: 0))
        editor.textView.scrollRangeToVisible(editor.textView.selectedRange())
        let clipView = editor.scrollView.contentView
        let insets = clipView.contentInsets
        func distanceFromEdge() throws -> CGFloat {
            let caret = try visibleFrame(of: editor.textView.selectedRange(), in: editor)
            return orientation == .vertical
                ? caret.minX - insets.left
                : clipView.bounds.height - insets.bottom - caret.maxY
        }
        var bounds = clipView.bounds
        let distance = try distanceFromEdge()
        if orientation == .vertical {
            bounds.origin.x += distance
        } else {
            bounds.origin.y -= distance
        }
        clipView.scroll(to: bounds.origin)
        editor.layoutManager.textViewportLayoutController.layoutViewport()
        try #require(abs(distanceFromEdge()) <= 1)
        for _ in 0 ..< 3 {
            editor.textView.doCommand(by: command)
            try await Task.sleep(for: .milliseconds(30))
            #expect(try abs(distanceFromEdge()) <= 1)
        }
    }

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

    /// 見えている範囲の左上から測った、文字の帯
    private func visibleFrame(of range: NSRange, in editor: EditorWindowController) throws -> NSRect {
        let layoutManager = editor.layoutManager
        let textRange = try #require(layoutManager.textRange(for: range))
        var frame: NSRect?
        layoutManager.enumerateTextSegments(in: textRange, type: .standard) { _, segment, _, _ in
            frame = segment
            return false
        }
        let origin = editor.textView.textContainerOrigin
        return try visible(#require(frame).offsetBy(dx: origin.x, dy: origin.y), in: editor)
    }

    /// 見えている範囲の左上から測った、最初か最後の行の帯
    private func visibleBand(of editor: EditorWindowController, first: Bool) throws -> NSRect {
        try visible(band(of: editor, first: first), in: editor)
    }

    /// テキストビューの座標を、見えている範囲の左上から測った座標に変える
    private func visible(_ rect: NSRect, in editor: EditorWindowController) -> NSRect {
        let clipView = editor.scrollView.contentView
        let converted = clipView.convert(rect, from: editor.textView)
        return converted.offsetBy(dx: -clipView.bounds.minX, dy: -clipView.bounds.minY)
    }
}
