import CoreGraphics
import SwiftUI
import XCTest

@testable import Ode

final class BrowserSplitArrangementLayoutTests: XCTestCase {
    private let container = CGSize(width: 1000, height: 700)
    private let gap = BrowserSplitLayoutMetrics.interCardGap

    func testColumnsRowsAndGridProduceDisjointInBoundsFramesForTwoToFourPanes() {
        for arrangement in [SplitArrangement.columns, .rows, .grid] {
            for count in 2...4 {
                let result = BrowserSplitArrangementLayout.layout(
                    arrangement: arrangement,
                    containerSize: container,
                    slotFractions: BrowserSplitColumnLayout.equalFractions(count: count),
                    gap: gap
                )
                XCTAssertEqual(result.slotFrames.count, count, "\(arrangement) \(count) panes")
                for frame in result.slotFrames {
                    XCTAssertGreaterThan(frame.width, 0)
                    XCTAssertGreaterThan(frame.height, 0)
                    XCTAssertLessThanOrEqual(frame.maxX, container.width + 0.01)
                    XCTAssertLessThanOrEqual(frame.maxY, container.height + 0.01)
                }
                for i in 0..<result.slotFrames.count {
                    for j in (i + 1)..<result.slotFrames.count {
                        XCTAssertFalse(
                            result.slotFrames[i].intersects(result.slotFrames[j]),
                            "\(arrangement) pane \(i) overlaps \(j)"
                        )
                    }
                }
            }
        }
    }

    func testThreeAndFourPaneGridProducesExpectedAxesAndDividers() {
        let trio = BrowserSplitArrangementLayout.layout(
            arrangement: .grid,
            containerSize: container,
            slotFractions: [0.25, 0.25, 0.5],
            gap: gap
        )
        XCTAssertEqual(trio.slotFrames[2].width, container.width, accuracy: 0.5)
        XCTAssertEqual(Set(trio.dividers.map(\.kind)), [.gridTopColumn, .gridRow])

        let quad = BrowserSplitArrangementLayout.layout(
            arrangement: .grid,
            containerSize: container,
            slotFractions: [0.25, 0.25, 0.25, 0.25],
            gap: gap
        )
        XCTAssertEqual(
            Set(quad.dividers.map(\.kind)),
            [.gridTopColumn, .gridBottomColumn, .gridRow]
        )
    }

    func testDividerResizingMovesRequestedBoundaryWithoutViolatingMinimumsOrUnitySum() {
        let layout = BrowserSplitArrangementLayout.layout(
            arrangement: .grid,
            containerSize: container,
            slotFractions: [0.25, 0.25, 0.25, 0.25],
            gap: gap
        )
        for divider in layout.dividers {
            let next = BrowserSplitArrangementLayout.fractionsAfterDividerResize(
                arrangement: .grid,
                fractions: [0.25, 0.25, 0.25, 0.25],
                divider: divider,
                delta: 80,
                containerSize: container,
                gap: gap
            )
            XCTAssertEqual(next.reduce(0, +), 1.0, accuracy: 1e-6)
            XCTAssertTrue(next.allSatisfy { $0 > 0 })
            if divider.kind == .gridTopColumn {
                XCTAssertGreaterThan(next[0], next[1])
                XCTAssertEqual(next[2], next[3], accuracy: 1e-6)
            } else if divider.kind == .gridBottomColumn {
                XCTAssertGreaterThan(next[2], next[3])
                XCTAssertEqual(next[0], next[1], accuracy: 1e-6)
            } else if divider.kind == .gridRow {
                XCTAssertGreaterThan(next[0] + next[1], next[2] + next[3])
            }
        }
    }

    func testEdgeDragTargetsTopAndBottomBandsForRowsAndMiddleBandsForColumns() {
        let bounds = CGRect(x: 260, y: 0, width: 900, height: 600)
        XCTAssertEqual(
            BrowserSplitArrangementLayout.dropTarget(
                at: CGPoint(x: 600, y: 40),
                cardFrames: [bounds],
                containerBounds: bounds,
                currentArrangement: .columns
            ).index,
            0
        )
        XCTAssertEqual(
            BrowserSplitArrangementLayout.dropTarget(
                at: CGPoint(x: 600, y: 40),
                cardFrames: [bounds],
                containerBounds: bounds,
                currentArrangement: .columns
            ).arrangement,
            .rows
        )
        let bottom = BrowserSplitArrangementLayout.dropTarget(
            at: CGPoint(x: 600, y: 560),
            cardFrames: [bounds],
            containerBounds: bounds,
            currentArrangement: .columns
        )
        XCTAssertEqual(bottom.index, 1)
        XCTAssertEqual(bottom.arrangement, .rows)

        let middleRight = BrowserSplitArrangementLayout.dropTarget(
            at: CGPoint(x: 900, y: 300),
            cardFrames: [bounds],
            containerBounds: bounds,
            currentArrangement: .columns
        )
        XCTAssertEqual(middleRight.index, 1)
        XCTAssertEqual(middleRight.arrangement, .columns)
    }

    func testTrailingPanelCoexistsWithRowsAndGridWithoutOverlap() {
        let result = BrowserSplitArrangementLayout.layout(
            arrangement: .grid,
            containerSize: container,
            slotFractions: [0.25, 0.25, 0.25, 0.25],
            panelWidth: 320,
            gap: gap
        )
        XCTAssertEqual(result.slotFrames.count, 5)
        XCTAssertNotNil(result.panelDividerFrame)
        XCTAssertEqual(result.slotFrames[4].width, 320, accuracy: 0.5)
        XCTAssertTrue(result.slotFrames.prefix(4).allSatisfy { !$0.intersects(result.slotFrames[4]) })
    }
}
