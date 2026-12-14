import SwiftUI

/// The whole of "Fancy Move": when a Split View card can be picked up, which
/// slot the gap it leaves is standing in, and how the row is drawn while
/// somebody is carrying one.
///
/// Every decision is arithmetic over frames and booleans, for the same reason
/// the surface's focus guards are: the gesture itself is a local `NSEvent`
/// monitor no unit test can drive, so what *is* testable has to be the answers
/// it asks for rather than the asking.
extension BrowserSplitCardLift {
    // MARK: - Static Variables

    /// The modifiers that turn a press into a carry: the same pair that moves a
    /// card by keyboard.
    ///
    /// ⇧⌘← and ⇧⌘→ already mean "move this card one place"; ⇧⌘ and the pointer
    /// means "move this card to wherever I put it". One idea, one binding,
    /// reached two ways.
    static let carryModifiers: BrowserKeyboardModifierFlags = [.command, .shift]

    // MARK: - Actions - Carrying

    /// Whether a modified mouse-down lifts the card it landed in.
    ///
    /// The guards, in the order they read:
    ///
    /// - **⇧⌘, and nothing else.** The bare click is how focus moves between
    ///   cards, and how web content receives every click somebody makes;
    ///   reordering has to ask for itself. The match is exact rather than a
    ///   containment test, so ⌥⇧⌘ and ⌃⇧⌘ stay available to the page and to
    ///   whatever else may want them.
    /// - **Inside a card.** The insets around the row, and the row's own gaps,
    ///   are not cards.
    /// - **Not a divider.** The handles overhang the cards they separate, so a
    ///   point a few units inside a card's edge is both inside that card and
    ///   under the control that resizes it. The resize wins: it is the older
    ///   affordance and the one already under the pointer's own cursor.
    /// - **More than one card.** A lone card has nowhere to go.
    /// - **No sidebar drag, no command palette.** Both already own the pointer,
    ///   exactly as they do for click-to-focus.
    ///
    /// Focus is deliberately absent from this list, and the omission is the
    /// point: the card somebody is pointing at is the card they may pick up,
    /// whether or not the chrome is currently speaking for it. Nothing here can
    /// tell the focused card apart from any other.
    static func picksUp(
        modifiers: BrowserKeyboardModifierFlags,
        isInsideCard: Bool,
        isOverDivider: Bool,
        memberCount: Int,
        isDraggingSidebarItem: Bool,
        isCommandPalettePresented: Bool
    ) -> Bool {
        modifiers == carryModifiers
            && isInsideCard
            && !isOverDivider
            && memberCount > 1
            && !isDraggingSidebarItem
            && !isCommandPalettePresented
    }

    /// The card `point` landed in, resolved against the row's own membership.
    ///
    /// The registry is keyed by tab and outlives the cards in it: a member the
    /// row is animating out keeps its frame until SwiftUI runs its
    /// disappearance, and a frame left behind by a card that has gone overlaps
    /// the cards that closed up around it. A lookup over the registry alone
    /// therefore has two ways to answer wrongly — with a tab that is no longer a
    /// member, or with whichever of two overlapping frames a dictionary happened
    /// to visit first — and a pickup that resolved a stranger simply refused,
    /// silently, leaving the press to be an ordinary click.
    ///
    /// Asking the members first removes both. Membership is the row's order, the
    /// answer carries the slot as well as the tab, and a frame belonging to
    /// nobody on show is not a card anybody can be pointing at.
    static func card<Member: Identifiable>(
        at point: CGPoint,
        members: [Member],
        cardFrames: [UUID: CGRect]
    ) -> (tabID: UUID, index: Int, frame: CGRect)? where Member.ID == UUID {
        for (index, member) in members.enumerated() {
            guard let frame = cardFrames[member.id],
                !frame.isEmpty,
                frame.contains(point)
            else { continue }
            return (member.id, index, frame)
        }
        return nil
    }

    /// The cards on show, in reading order — the only frames a divider between
    /// two of them may be measured from.
    ///
    /// Restricted to members for the same reason `card(at:members:cardFrames:)`
    /// is: a frame left behind by a departing card sits between two that are
    /// still there, and the midpoint between it and its neighbour lands in the
    /// middle of a card, which would read a whole column as a resize divider and
    /// refuse every pickup inside it.
    static func orderedMemberFrames<Member: Identifiable>(
        members: [Member],
        cardFrames: [UUID: CGRect]
    ) -> [CGRect] where Member.ID == UUID {
        BrowserSplitColumnLayout.orderedCardFrames(members.compactMap { cardFrames[$0.id] })
    }

    /// Whether `point` belongs to the divider between two cards (horizontal or
    /// vertical) rather than to the card whose frame contains it.
    static func isOverDivider(
        _ point: CGPoint,
        orderedCardFrames: [CGRect],
        panelFrame: CGRect? = nil,
        hitWidth: CGFloat = BrowserSplitLayoutMetrics.resizeHandleHitWidth
    ) -> Bool {
        let reach = max(0, hitWidth) / 2
        let frames = orderedCardFrames.filter { !$0.isEmpty } + (panelFrame.map { [$0] } ?? [])
        for first in frames.indices {
            for second in frames.indices where first < second {
                let a = frames[first]
                let b = frames[second]
                if spansColumnDivider(point, between: a, and: b, reach: reach)
                    || spansRowDivider(point, between: a, and: b, reach: reach)
                {
                    return true
                }
            }
        }
        return false
    }

    private static func spansColumnDivider(_ point: CGPoint, between a: CGRect, and b: CGRect, reach: CGFloat) -> Bool {
        let (leading, trailing) = a.minX <= b.minX ? (a, b) : (b, a)
        guard leading.maxX <= trailing.minX + 1,
            max(leading.minY, trailing.minY) < min(leading.maxY, trailing.maxY)
        else { return false }
        let midpoint = (leading.maxX + trailing.minX) / 2
        return abs(point.x - midpoint) <= reach
            && point.y >= max(leading.minY, trailing.minY)
            && point.y <= min(leading.maxY, trailing.maxY)
    }

    private static func spansRowDivider(_ point: CGPoint, between a: CGRect, and b: CGRect, reach: CGFloat) -> Bool {
        let (top, bottom) = a.minY <= b.minY ? (a, b) : (b, a)
        guard top.maxY <= bottom.minY + 1,
            max(top.minX, bottom.minX) < min(top.maxX, bottom.maxX)
        else { return false }
        let midpoint = (top.maxY + bottom.minY) / 2
        return abs(point.y - midpoint) <= reach
            && point.x >= max(top.minX, bottom.minX)
            && point.x <= min(top.maxX, bottom.maxX)
    }

    /// The slot the carried card would drop into, from where the pointer is and
    /// where the cards it is *not* carrying are.
    static func gapIndex(
        at point: CGPoint,
        cardFrames: [UUID: CGRect],
        lifted liftedTabID: UUID,
        arrangement: SplitArrangement = .columns,
        layoutDirection: LayoutDirection
    ) -> Int {
        let validNeighbours = cardFrames.compactMap {
            $0.key == liftedTabID || $0.value.isEmpty ? nil : $0.value
        }
        switch arrangement {
        case .rows:
            return BrowserSplitArrangementLayout.dropTarget(
                at: point,
                cardFrames: validNeighbours,
                currentArrangement: .rows
            ).index
        case .grid:
            guard !validNeighbours.isEmpty else { return 0 }
            let effectivePoint: CGPoint
            if layoutDirection == .rightToLeft {
                let bounds = validNeighbours.dropFirst().reduce(validNeighbours[0]) { $0.union($1) }
                effectivePoint = CGPoint(x: bounds.minX + bounds.maxX - point.x, y: point.y)
            } else {
                effectivePoint = point
            }
            return min(
                validNeighbours.count,
                BrowserSplitArrangementLayout.dropTarget(
                    at: effectivePoint,
                    cardFrames: validNeighbours,
                    currentArrangement: .grid
                ).index
            )
        case .columns:
            let neighbours = BrowserSplitColumnLayout.orderedCardFrames(validNeighbours)
            let passed = BrowserSplitColumnLayout.insertionIndex(
                at: point,
                orderedCardFrames: neighbours
            )
            guard layoutDirection == .rightToLeft else { return passed }
            return neighbours.count - passed
        }
    }

    /// The row as it is drawn while one card is being carried: the lifted member
    /// moved to the gap, everybody else closed up around where it was.
    ///
    /// The lifted member stays in the list rather than standing down for a slot
    /// of its own, and that is the whole reason a lift never remounts a card.
    /// Its `UUID` is still the identity at the gap's position, so `ForEach`
    /// moves the host it already has instead of building a second one for a live
    /// `WKWebView` to be handed to. The card simply stops drawing while it is
    /// away.
    ///
    /// It is also why the drop is invisible: the row is already in the order the
    /// commit produces, so the session catching up changes nothing on screen.
    static func displayMembers<Member: Identifiable>(
        _ members: [Member],
        lifted liftedTabID: UUID?,
        gapIndex: Int
    ) -> [Member] where Member.ID == UUID {
        guard let liftedTabID,
            let sourceIndex = members.firstIndex(where: { $0.id == liftedTabID })
        else { return members }
        var ordered = members
        let lifted = ordered.remove(at: sourceIndex)
        ordered.insert(lifted, at: min(max(gapIndex, 0), ordered.count))
        return ordered
    }

    /// Where inside the card the pointer took hold, as a fraction of it on each
    /// axis.
    ///
    /// The preview is scaled about this point rather than about its centre, so
    /// the pixel somebody grabbed stays under the cursor for the whole carry
    /// however far the card rises.
    static func grabFraction(pointer: CGPoint, in cardFrame: CGRect) -> CGPoint {
        CGPoint(
            x: fraction(pointer.x - cardFrame.minX, of: cardFrame.width),
            y: fraction(pointer.y - cardFrame.minY, of: cardFrame.height)
        )
    }

    /// Whether carrying a card to `pointer` (in the split surface's card-frame
    /// space) aims at the visible sidebar (`sidebarFrame` in window-global space)
    /// to detach it back into a regular tab.
    static func detachesIntoSidebar(
        pointer: CGPoint,
        surfaceOrigin: CGPoint,
        sidebarFrame: CGRect?
    ) -> Bool {
        guard let sidebarFrame, !sidebarFrame.isEmpty else { return false }
        return sidebarFrame.contains(
            CGPoint(x: surfaceOrigin.x + pointer.x, y: surfaceOrigin.y + pointer.y)
        )
    }

    /// A degenerate card is grabbed in the middle, which is the one answer that
    /// cannot put the preview somewhere absurd.
    private static func fraction(
        _ distance: CGFloat,
        of extent: CGFloat
    ) -> CGFloat {
        guard extent > 0, distance.isFinite else { return 0.5 }
        return min(max(distance / extent, 0), 1)
    }
}
