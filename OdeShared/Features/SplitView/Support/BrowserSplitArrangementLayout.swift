import CoreGraphics
import SwiftUI

/// Pure deterministic frame and divider geometry for all Split View arrangements
/// (`.columns`, `.rows`, and `.grid`), including multi-axis divider resizes and
/// sidebar edge-drop targeting.
enum BrowserSplitArrangementLayout {
    enum DividerKind: Equatable, Sendable {
        case column(Int)
        case row(Int)
        case gridTopColumn
        case gridBottomColumn
        case gridRow
    }

    struct DividerGeometry: Equatable, Identifiable, Sendable {
        let id: Int
        let axis: Axis
        let frame: CGRect
        let kind: DividerKind
    }

    struct Result: Equatable, Sendable {
        let slotFrames: [CGRect]
        let dividers: [DividerGeometry]
        let panelDividerFrame: CGRect?
    }

    static let minimumCardHeight: CGFloat = 140
    static let edgeBandFraction: CGFloat = 0.22
    static let maximumEdgeBandThickness: CGFloat = 120

    /// Lays out all member/placeholder slots (and optional trailing panel) inside
    /// `containerSize` using logical leading-relative X coordinates (`minX = 0` at leading edge).
    static func layout(
        arrangement: SplitArrangement,
        containerSize: CGSize,
        slotFractions: [Double],
        panelWidth: CGFloat? = nil,
        gap: CGFloat = BrowserSplitLayoutMetrics.interCardGap,
        minimumWidth: CGFloat = BrowserSplitLayoutMetrics.minimumCardWidth,
        minimumHeight: CGFloat = minimumCardHeight,
        handleThickness: CGFloat = BrowserSplitLayoutMetrics.resizeHandleHitWidth
    ) -> Result {
        let totalWidth = max(0, containerSize.width)
        let totalHeight = max(0, containerSize.height)
        guard !slotFractions.isEmpty else {
            return Result(slotFrames: [], dividers: [], panelDividerFrame: nil)
        }
        let reservedPanel = panelWidth.map { max(0, $0) }
        let memberWidth =
            reservedPanel.map {
                BrowserSplitPanelLayout.memberContainerWidth(containerWidth: totalWidth, panelWidth: $0, gap: gap)
            } ?? totalWidth
        let memberSize = CGSize(width: memberWidth, height: totalHeight)
        let shares = BrowserSplitColumnLayout.normalizedFractions(slotFractions)

        var (frames, dividers) = memberLayout(
            arrangement: effectiveArrangement(arrangement, count: shares.count),
            memberSize: memberSize,
            shares: shares,
            gap: gap,
            minimumWidth: minimumWidth,
            minimumHeight: minimumHeight,
            handleThickness: handleThickness
        )

        var panelDivider: CGRect?
        if let reservedPanel {
            let panelX = memberWidth + gap
            frames.append(CGRect(x: panelX, y: 0, width: reservedPanel, height: totalHeight))
            panelDivider = CGRect(
                x: memberWidth + gap / 2 - handleThickness / 2,
                y: 0,
                width: handleThickness,
                height: totalHeight
            )
        }
        return Result(slotFrames: frames, dividers: dividers, panelDividerFrame: panelDivider)
    }

    /// Updates fractions when dragging `divider` by `delta` points along its active axis.
    static func fractionsAfterDividerResize(
        arrangement: SplitArrangement,
        fractions: [Double],
        divider: DividerGeometry,
        delta: CGFloat,
        containerSize: CGSize,
        gap: CGFloat = BrowserSplitLayoutMetrics.interCardGap,
        minimumWidth: CGFloat = BrowserSplitLayoutMetrics.minimumCardWidth,
        minimumHeight: CGFloat = minimumCardHeight
    ) -> [Double] {
        let shares = BrowserSplitColumnLayout.normalizedFractions(fractions)
        switch divider.kind {
        case .column(let index):
            return BrowserSplitColumnLayout.fractionsAfterResize(
                fractions: shares, dividerIndex: index, delta: delta,
                containerWidth: containerSize.width, gap: gap, minimum: minimumWidth)
        case .row(let index):
            return BrowserSplitColumnLayout.fractionsAfterResize(
                fractions: shares, dividerIndex: index, delta: delta,
                containerWidth: containerSize.height, gap: gap, minimum: minimumHeight)
        case .gridTopColumn:
            return resizedGridPair(
                shares: shares, start: 0, delta: delta, totalWidth: containerSize.width, gap: gap, minimum: minimumWidth
            )
        case .gridBottomColumn:
            return resizedGridPair(
                shares: shares, start: 2, delta: delta, totalWidth: containerSize.width, gap: gap, minimum: minimumWidth
            )
        case .gridRow:
            return resizedGridRows(
                shares: shares, delta: delta, totalHeight: containerSize.height, gap: gap, minimum: minimumHeight)
        }
    }

    /// Resolves drop slot index and arrangement for a dragged sidebar tab over the content area.
    static func dropTarget(
        at point: CGPoint,
        cardFrames: [CGRect],
        containerBounds: CGRect? = nil,
        currentArrangement: SplitArrangement
    ) -> (index: Int, arrangement: SplitArrangement) {
        let nonEmpty = cardFrames.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return (0, .columns) }
        if currentArrangement == .rows {
            return (verticalInsertionIndex(at: point, frames: nonEmpty), .rows)
        }
        if currentArrangement == .grid, nonEmpty.count >= 2 {
            return (gridInsertionIndex(at: point, frames: nonEmpty), .grid)
        }
        let bounds = containerBounds ?? nonEmpty.dropFirst().reduce(nonEmpty[0]) { $0.union($1) }
        let band = min(maximumEdgeBandThickness, bounds.height * edgeBandFraction)
        if band > 0, point.y <= bounds.minY + band {
            return (0, .rows)
        }
        if band > 0, point.y >= bounds.maxY - band {
            return (nonEmpty.count, .rows)
        }
        let ordered = BrowserSplitColumnLayout.orderedCardFrames(nonEmpty)
        return (BrowserSplitColumnLayout.insertionIndex(at: point, orderedCardFrames: ordered), .columns)
    }

    /// Infers the active on-screen arrangement when card frames are measured without metadata.
    static func inferredArrangement(from cardFrames: [CGRect]) -> SplitArrangement {
        let valid = cardFrames.filter { !$0.isEmpty }
        guard valid.count > 1 else { return .columns }
        let xs = Set(valid.map { Int(($0.minX / 8).rounded()) })
        let ys = Set(valid.map { Int(($0.minY / 8).rounded()) })
        if ys.count > 1 && xs.count > 1 { return .grid }
        if ys.count > 1 { return .rows }
        return .columns
    }

    private static func effectiveArrangement(_ arrangement: SplitArrangement, count: Int) -> SplitArrangement {
        guard count > 1 else { return .columns }
        if arrangement == .grid && count == 2 { return .columns }
        return arrangement
    }

    private static func memberLayout(
        arrangement: SplitArrangement,
        memberSize: CGSize,
        shares: [Double],
        gap: CGFloat,
        minimumWidth: CGFloat,
        minimumHeight: CGFloat,
        handleThickness: CGFloat
    ) -> ([CGRect], [DividerGeometry]) {
        switch arrangement {
        case .columns:
            return columnsLayout(
                size: memberSize, shares: shares, gap: gap, minimumWidth: minimumWidth, handleThickness: handleThickness
            )
        case .rows:
            return rowsLayout(
                size: memberSize, shares: shares, gap: gap, minimumHeight: minimumHeight,
                handleThickness: handleThickness)
        case .grid:
            return gridLayout(
                size: memberSize, shares: shares, gap: gap, minimumWidth: minimumWidth, minimumHeight: minimumHeight,
                handleThickness: handleThickness)
        }
    }

    private static func columnsLayout(
        size: CGSize,
        shares: [Double],
        gap: CGFloat,
        minimumWidth: CGFloat,
        handleThickness: CGFloat
    ) -> ([CGRect], [DividerGeometry]) {
        let widths = BrowserSplitColumnLayout.widths(
            containerWidth: size.width, fractions: shares, gap: gap, minimum: minimumWidth)
        var frames: [CGRect] = []
        var dividers: [DividerGeometry] = []
        var x: CGFloat = 0
        for (index, width) in widths.enumerated() {
            frames.append(CGRect(x: x, y: 0, width: width, height: size.height))
            if index < widths.count - 1 {
                dividers.append(
                    DividerGeometry(
                        id: index,
                        axis: .horizontal,
                        frame: CGRect(
                            x: x + width + gap / 2 - handleThickness / 2, y: 0, width: handleThickness,
                            height: size.height),
                        kind: .column(index)
                    ))
            }
            x += width + gap
        }
        return (frames, dividers)
    }

    private static func rowsLayout(
        size: CGSize,
        shares: [Double],
        gap: CGFloat,
        minimumHeight: CGFloat,
        handleThickness: CGFloat
    ) -> ([CGRect], [DividerGeometry]) {
        let heights = BrowserSplitColumnLayout.widths(
            containerWidth: size.height, fractions: shares, gap: gap, minimum: minimumHeight)
        var frames: [CGRect] = []
        var dividers: [DividerGeometry] = []
        var y: CGFloat = 0
        for (index, height) in heights.enumerated() {
            frames.append(CGRect(x: 0, y: y, width: size.width, height: height))
            if index < heights.count - 1 {
                dividers.append(
                    DividerGeometry(
                        id: index,
                        axis: .vertical,
                        frame: CGRect(
                            x: 0, y: y + height + gap / 2 - handleThickness / 2, width: size.width,
                            height: handleThickness),
                        kind: .row(index)
                    ))
            }
            y += height + gap
        }
        return (frames, dividers)
    }

    private static func gridLayout(
        size: CGSize,
        shares: [Double],
        gap: CGFloat,
        minimumWidth: CGFloat,
        minimumHeight: CGFloat,
        handleThickness: CGFloat
    ) -> ([CGRect], [DividerGeometry]) {
        let topPair = Array(shares.prefix(2))
        let bottomPair = Array(shares.dropFirst(2))
        let rowShares = [topPair.reduce(0, +), bottomPair.reduce(0, +)]
        let rowHeights = BrowserSplitColumnLayout.widths(
            containerWidth: size.height, fractions: rowShares, gap: gap, minimum: minimumHeight)
        let topHeight = rowHeights[0]
        let bottomHeight = rowHeights.count > 1 ? rowHeights[1] : 0
        let bottomY = topHeight + gap

        var frames: [CGRect] = []
        var dividers: [DividerGeometry] = []
        let topWidths = BrowserSplitColumnLayout.widths(
            containerWidth: size.width, fractions: topPair, gap: gap, minimum: minimumWidth)
        frames.append(CGRect(x: 0, y: 0, width: topWidths[0], height: topHeight))
        if topWidths.count > 1 {
            frames.append(CGRect(x: topWidths[0] + gap, y: 0, width: topWidths[1], height: topHeight))
            dividers.append(
                DividerGeometry(
                    id: 0,
                    axis: .horizontal,
                    frame: CGRect(
                        x: topWidths[0] + gap / 2 - handleThickness / 2, y: 0, width: handleThickness, height: topHeight
                    ),
                    kind: .gridTopColumn
                ))
        }
        if bottomPair.count == 1 {
            frames.append(CGRect(x: 0, y: bottomY, width: size.width, height: bottomHeight))
        } else if bottomPair.count >= 2 {
            let bottomWidths = BrowserSplitColumnLayout.widths(
                containerWidth: size.width, fractions: bottomPair, gap: gap, minimum: minimumWidth)
            frames.append(CGRect(x: 0, y: bottomY, width: bottomWidths[0], height: bottomHeight))
            frames.append(CGRect(x: bottomWidths[0] + gap, y: bottomY, width: bottomWidths[1], height: bottomHeight))
            dividers.append(
                DividerGeometry(
                    id: 2,
                    axis: .horizontal,
                    frame: CGRect(
                        x: bottomWidths[0] + gap / 2 - handleThickness / 2, y: bottomY, width: handleThickness,
                        height: bottomHeight),
                    kind: .gridBottomColumn
                ))
        }
        dividers.append(
            DividerGeometry(
                id: 1,
                axis: .vertical,
                frame: CGRect(
                    x: 0, y: topHeight + gap / 2 - handleThickness / 2, width: size.width, height: handleThickness),
                kind: .gridRow
            ))
        return (frames, dividers)
    }

    private static func resizedGridPair(
        shares: [Double],
        start: Int,
        delta: CGFloat,
        totalWidth: CGFloat,
        gap: CGFloat,
        minimum: CGFloat
    ) -> [Double] {
        guard start + 1 < shares.count else { return shares }
        let pairSum = shares[start] + shares[start + 1]
        guard pairSum > 0 else { return shares }
        let local = BrowserSplitColumnLayout.fractionsAfterResize(
            fractions: [shares[start] / pairSum, shares[start + 1] / pairSum],
            dividerIndex: 0,
            delta: delta,
            containerWidth: totalWidth,
            gap: gap,
            minimum: minimum
        )
        var next = shares
        next[start] = local[0] * pairSum
        next[start + 1] = local[1] * pairSum
        return BrowserSplitColumnLayout.normalizedFractions(next)
    }

    private static func resizedGridRows(
        shares: [Double],
        delta: CGFloat,
        totalHeight: CGFloat,
        gap: CGFloat,
        minimum: CGFloat
    ) -> [Double] {
        guard shares.count >= 3 else { return shares }
        let topSum = shares[0] + shares[1]
        let bottomSum = shares.dropFirst(2).reduce(0, +)
        guard topSum > 0, bottomSum > 0 else { return shares }
        let rows = BrowserSplitColumnLayout.fractionsAfterResize(
            fractions: [topSum, bottomSum],
            dividerIndex: 0,
            delta: delta,
            containerWidth: totalHeight,
            gap: gap,
            minimum: minimum
        )
        var next = shares
        for index in 0..<2 { next[index] = shares[index] * (rows[0] / topSum) }
        for index in 2..<shares.count { next[index] = shares[index] * (rows[1] / bottomSum) }
        return BrowserSplitColumnLayout.normalizedFractions(next)
    }

    private static func verticalInsertionIndex(at point: CGPoint, frames: [CGRect]) -> Int {
        let ordered = frames.sorted { $0.minY < $1.minY }
        var index = 0
        for frame in ordered {
            guard point.y > frame.midY else { break }
            index += 1
        }
        return index
    }

    private static func gridInsertionIndex(at point: CGPoint, frames: [CGRect]) -> Int {
        let sorted = frames.sorted { lhs, rhs in
            abs(lhs.minY - rhs.minY) > 16 ? lhs.minY < rhs.minY : lhs.minX < rhs.minX
        }
        var index = 0
        for frame in sorted {
            if point.y > frame.maxY || (point.y >= frame.minY && point.x > frame.midX) {
                index += 1
            } else if point.y < frame.minY {
                break
            }
        }
        return index
    }
}
