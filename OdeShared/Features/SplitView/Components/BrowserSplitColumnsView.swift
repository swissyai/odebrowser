import SwiftUI

/// Ode's split-view layout manager: columns, stacked rows, or a 2x2 grid of
/// cards, the gaps between them, and the multi-axis dividers in those gaps.
///
/// All slots live inside a single `ZStack` + `ForEach` positioned by frame and
/// offset so switching arrangements, resizing, or reordering never remounts a
/// live `WKWebView` or Chromium host.
struct BrowserSplitColumnsView<Member: Identifiable, Content: View, Panel: View>: View where Member.ID == UUID {
    let members: [Member]
    let focusedTabID: UUID?
    let frameInsets: EdgeInsets
    let accent: Color
    let placeholderIndex: Int?
    let liftedTabID: UUID?
    @Binding var widthTransaction: BrowserSplitWidthTransaction
    let onResizeCommit: ([Double]) -> Void
    let onFocus: (UUID) -> Void
    let usesTransparentInnerSurface: (Member) -> Bool
    @ViewBuilder let content: (Member, Bool) -> Content
    var arrangement: SplitArrangement = .columns
    let panel: BrowserSplitPanelColumn?
    let onPanelResizeCommit: (CGFloat) -> Void
    @ViewBuilder let panelContent: Panel

    @Environment(\.browserWindowCornerRadius) private var windowCornerRadius
    @Environment(\.browserSplitUsesBorderlessFrame) private var borderless
    @Environment(\.browserSplitInterCardGap) private var interCardGap
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var panelWidthTransaction = BrowserSplitPanelWidthTransaction()

    private var appearance: BrowserChromeAppearance { .device(windowCornerRadius: windowCornerRadius) }

    var body: some View {
        GeometryReader { proxy in
            columns(containerSize: proxy.size)
        }
        .padding(frameInsets)
        .animation(
            OdeMotion.collection.unlessReducingMotion(reduceMotion),
            value: slots.map(\.id)
        )
        .animation(
            OdeMotion.collection.unlessReducingMotion(reduceMotion),
            value: arrangement
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Split View Columns")
        .onChange(of: panel) {
            panelWidthTransaction = BrowserSplitPanelWidthTransaction()
        }
    }

    private func columns(containerSize: CGSize) -> some View {
        let showsPanel = panel != nil
        let panelWidth = showsPanel ? resolvedPanelWidth(containerWidth: containerSize.width) : nil
        let layout = BrowserSplitArrangementLayout.layout(
            arrangement: arrangement,
            containerSize: containerSize,
            slotFractions: slotFractions,
            panelWidth: panelWidth,
            gap: interCardGap
        )
        let memberContainerSize = CGSize(
            width: panelWidth.map {
                BrowserSplitPanelLayout.memberContainerWidth(
                    containerWidth: containerSize.width,
                    panelWidth: $0,
                    gap: interCardGap
                )
            } ?? containerSize.width,
            height: containerSize.height
        )
        return ZStack(alignment: .topLeading) {
            cardSlots(frames: layout.slotFrames)
            if showsDividers {
                dividers(layout.dividers, memberContainerSize: memberContainerSize)
                if let panelFrame = layout.panelDividerFrame, let width = panelWidth, width > 0 {
                    panelDivider(frame: panelFrame, panelWidth: width)
                }
            }
        }
        .frame(width: containerSize.width, height: containerSize.height, alignment: .topLeading)
        .coordinateSpace(BrowserSplitResizeSpace.coordinateSpace)
    }

    private func cardSlots(frames: [CGRect]) -> some View {
        ForEach(Array(slots.enumerated()), id: \.element.id) { entry in
            let frame = frame(at: entry.offset, in: frames)
            columnSlot(entry.element, size: frame.size)
                .offset(x: layoutDirection.leadingOffset(frame.minX), y: frame.minY)
                .zIndex(cardZIndex(for: entry.element))
        }
    }

    @ViewBuilder
    private func columnSlot(
        _ slot: BrowserSplitColumnSlot<Member>,
        size: CGSize
    ) -> some View {
        let surface = slotSurface(slot).frame(width: size.width, height: size.height)

        switch slot {
        case .member(let member) where member.id == liftedTabID:
            surface.accessibilityHidden(true)
        case .member(let member):
            surface
                .overlay {
                    if members.count > 1 {
                        BrowserSplitCardFocusIndicator(
                            isFocused: member.id == focusedTabID,
                            accent: accent,
                            cornerRadius: borderless ? 0 : appearance.framedPageCornerRadius
                        )
                    }
                }
                .accessibilityAction(named: "Focus This Split View Card") {
                    onFocus(member.id)
                }
        case .placeholder:
            surface
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Add to Split View")
        case .panel:
            surface
        }
    }

    private func slotSurface(_ slot: BrowserSplitColumnSlot<Member>) -> some View {
        let isGap = slot.member.map { $0.id == liftedTabID } ?? false
        return BrowserRootContentSurface(
            cornerRadius: borderless ? 0 : appearance.framedPageCornerRadius,
            frameInsets: EdgeInsets(),
            usesTransparentInnerSurface: isGap
                ? false
                : slot.member.map(usesTransparentInnerSurface) ?? false,
            showsBoundary: !borderless
        ) {
            switch slot {
            case .member(let member):
                content(member, member.id == focusedTabID)
                    .opacity(isGap ? 0 : 1)
            case .placeholder:
                BrowserSplitPlaceholderCard()
            case .panel:
                panelContent
            }
        }
    }

    private func dividers(
        _ dividers: [BrowserSplitArrangementLayout.DividerGeometry],
        memberContainerSize: CGSize
    ) -> some View {
        ForEach(dividers) { divider in
            BrowserSplitCardResizeHandle(
                dividerIndex: divider.id,
                axis: divider.axis,
                resize: { delta in
                    resize(divider: divider, delta: delta, containerSize: memberContainerSize)
                },
                commit: {
                    guard let committed = widthTransaction.commit() else { return }
                    onResizeCommit(committed)
                },
                accessibilityTitle: divider.axis == .horizontal
                    ? "Resize Split View Columns"
                    : "Resize Split View Rows"
            )
            .frame(width: divider.frame.width, height: divider.frame.height)
            .offset(x: layoutDirection.leadingOffset(divider.frame.minX), y: divider.frame.minY)
        }
    }

    private func resize(
        divider: BrowserSplitArrangementLayout.DividerGeometry,
        delta: CGFloat,
        containerSize: CGSize
    ) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            widthTransaction.resize { baseline in
                BrowserSplitArrangementLayout.fractionsAfterDividerResize(
                    arrangement: arrangement,
                    fractions: baseline,
                    divider: divider,
                    delta: delta,
                    containerSize: containerSize,
                    gap: interCardGap
                )
            }
        }
    }

    private func panelDivider(frame: CGRect, panelWidth: CGFloat) -> some View {
        BrowserSplitCardResizeHandle(
            dividerIndex: members.count - 1,
            axis: .horizontal,
            resize: resizePanel,
            commit: commitPanelResize,
            accessibilityTitle: "Resize Extension Side Panel",
            accessibilityMeasurement: "\(Int(panelWidth)) points",
            accessibilityDirection: -1
        )
        .frame(width: frame.width, height: frame.height)
        .offset(x: layoutDirection.leadingOffset(frame.minX), y: frame.minY)
    }

    private func resizePanel(delta: CGFloat) {
        guard let panel else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            panelWidthTransaction.resize(startingAt: panel.requestedWidth, delta: delta)
        }
    }

    private func commitPanelResize() {
        guard let width = panelWidthTransaction.commit() else { return }
        onPanelResizeCommit(width)
    }

    private var showsDividers: Bool {
        resolvedPlaceholderIndex == nil && liftedTabID == nil && members.count > 1
    }

    private var slots: [BrowserSplitColumnSlot<Member>] {
        BrowserSplitColumnSlot.slots(
            members: members,
            placeholderIndex: placeholderIndex,
            includesPanel: panel != nil
        )
    }

    private func resolvedPanelWidth(containerWidth: CGFloat) -> CGFloat {
        BrowserSplitPanelLayout.resolvedWidth(
            requestedWidth: panelWidthTransaction.width ?? panel?.requestedWidth
                ?? BrowserSplitPanelLayoutMetrics.defaultWidth,
            containerWidth: containerWidth,
            memberCount: members.count + (resolvedPlaceholderIndex == nil ? 0 : 1),
            gap: interCardGap
        )
    }

    private var slotFractions: [Double] {
        guard let placeholderIndex = resolvedPlaceholderIndex else {
            return resolvedFractions
        }
        return BrowserSplitColumnLayout.fractionsInserting(
            at: placeholderIndex,
            into: resolvedFractions
        )
    }

    private var resolvedFractions: [Double] {
        BrowserSplitColumnLayout.seedFractions(
            persisted: widthTransaction.fractions,
            memberCount: members.count
        )
    }

    private var resolvedPlaceholderIndex: Int? {
        guard let placeholderIndex,
            placeholderIndex >= 0,
            placeholderIndex <= members.count
        else { return nil }
        return placeholderIndex
    }

    private func frame(at index: Int, in frames: [CGRect]) -> CGRect {
        frames.indices.contains(index) ? frames[index] : .zero
    }

    private func cardZIndex(for slot: BrowserSplitColumnSlot<Member>) -> Double {
        guard case .member(let member) = slot,
            member.id == focusedTabID
        else { return BrowserSplitLayoutMetrics.restingCardZIndex }
        return BrowserSplitLayoutMetrics.focusedCardZIndex
    }
}

extension BrowserSplitColumnsView where Panel == EmptyView {
    init(
        members: [Member], focusedTabID: UUID?, frameInsets: EdgeInsets,
        accent: Color, placeholderIndex: Int?, liftedTabID: UUID?,
        widthTransaction: Binding<BrowserSplitWidthTransaction>,
        onResizeCommit: @escaping ([Double]) -> Void,
        onFocus: @escaping (UUID) -> Void,
        usesTransparentInnerSurface: @escaping (Member) -> Bool,
        arrangement: SplitArrangement = .columns,
        @ViewBuilder content: @escaping (Member, Bool) -> Content
    ) {
        self.init(
            members: members, focusedTabID: focusedTabID, frameInsets: frameInsets,
            accent: accent, placeholderIndex: placeholderIndex, liftedTabID: liftedTabID,
            widthTransaction: widthTransaction, onResizeCommit: onResizeCommit,
            onFocus: onFocus, usesTransparentInnerSurface: usesTransparentInnerSurface,
            content: content, arrangement: arrangement, panel: nil, onPanelResizeCommit: { _ in },
            panelContent: { EmptyView() }
        )
    }
}

extension EnvironmentValues {
    @Entry var browserSplitUsesBorderlessFrame = false
    @Entry var browserSplitInterCardGap = BrowserSplitLayoutMetrics.interCardGap
}
