import Foundation

extension EditorSettings {
    var minimumInset: CGFloat {
        fontSize * 2
    }

    var lineNumberGutter: CGFloat {
        minimumInset * 2
    }

    func lineInsets(
        clipLength: CGFloat,
        minimumLeading: CGFloat,
        minimumTrailing: CGFloat
    ) -> (leading: CGFloat, trailing: CGFloat) {
        if showsManuscriptGuide, !usesReadableWidth {
            let cells = manuscriptCells(
                clipLength: clipLength,
                minimumLeading: minimumLeading,
                minimumTrailing: minimumTrailing
            )
            return (minimumLeading, clipLength - minimumLeading - fontSize * CGFloat(cells))
        }
        guard usesReadableWidth else { return (minimumLeading, minimumTrailing) }
        let maximumLength = showsManuscriptGuide
            ? fontSize * CGFloat(manuscriptCells(
                clipLength: clipLength,
                minimumLeading: minimumLeading,
                minimumTrailing: minimumTrailing
            ))
            : fontSize * readableWidth.ems(in: orientation)
        let centeringInset = ((clipLength - maximumLength) / 2).rounded(.down)
        if centeringInset >= max(minimumLeading, minimumTrailing) {
            return (centeringInset, centeringInset)
        }
        return (minimumLeading, max(minimumTrailing, (clipLength - maximumLength - minimumLeading).rounded(.down)))
    }

    func manuscriptCells(clipLength: CGFloat, minimumLeading: CGFloat, minimumTrailing: CGFloat) -> Int {
        let fitting = max(Int((clipLength - minimumLeading - minimumTrailing) / fontSize), 1)
        return usesReadableWidth ? min(Int(readableWidth.ems(in: orientation)), fitting) : fitting
    }

    /// 最後の行を、先頭を表示したときの最初の行と同じ位置まで上げられる量
    /// 改行で終わる文書の最後の空の行は、行間を含まない高さで組まれる
    func endSpace(clipSize: CGSize, clipInsets: NSEdgeInsets) -> CGFloat {
        let visibleLength = orientation == .vertical
            ? clipSize.width - clipInsets.left - clipInsets.right
            : clipSize.height - clipInsets.top - clipInsets.bottom
        let lineHeight = EditorWindowController.lineHeight(of: self)
        return max(visibleLength - lineHeight - LineHeightSegmentLayoutManager.bandOverhang * 2, 0)
    }

    /// 原稿用紙のマス数がウィンドウで決まるあいだ、行末の余白はマスに満たない端数で増減する。広げると、幅を変えるたびに本文とマス目が揺れる
    func crossInsetExpansion(clipLength: CGFloat, minimumLeading: CGFloat, minimumTrailing: CGFloat) -> CGFloat {
        if showsManuscriptGuide {
            let cells = manuscriptCells(
                clipLength: clipLength,
                minimumLeading: minimumLeading,
                minimumTrailing: minimumTrailing
            )
            guard usesReadableWidth, cells >= Int(readableWidth.ems(in: orientation)) else { return 0 }
        }
        let trailing = lineInsets(
            clipLength: clipLength,
            minimumLeading: minimumLeading,
            minimumTrailing: minimumTrailing
        ).trailing
        return min((trailing - minimumTrailing) / 2, fontSize * 4).rounded(.down)
    }
}
