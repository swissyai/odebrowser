import SwiftUI

/// Shared icon buttons, selection, and reordering for desktop and touch Space
/// pickers, over Spaces of the read model's identities or draft values.
struct OdeSpaceIconPicker<Space: BrowserSpaceIdentifying, SegmentContent: View>: View {
    // MARK: - Variables

    let spaces: [Space]
    let selectedSpaceID: UUID?
    let selectSpace: (UUID) -> Void
    var style: OdeSpaceIconPickerStyle = .compact
    var selectionTint: Color? = nil
    var accessibilityIdentifier: String?
    var moveSpace: ((UUID, UUID) -> Void)? = nil
    var reorderViewport = CGRect.zero
    var selectionPresentation: SpacePagerPresentation? = nil
    var segmentSize = CGSize(
        width: OdeSpaceIconPickerMetrics.segmentWidth,
        height: OdeSpaceIconPickerMetrics.segmentHeight)
    @ViewBuilder let segmentContent: (Space) -> SegmentContent

    @State private var reorder = OdeSpacePickerReordering()
    /// The Space whose quick panel is open, after a right-click on it.
    @State private var panelSpaceID: UUID?
    @State private var frames: [UUID: CGRect] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Actions - Drawing

    var body: some View {
        HStack(spacing: 0) {
            ForEach(spaces) { space in
                reorderableButton(space)
                    .zIndex(reorder.sourceID == space.id ? 1 : 0)
            }
        }
        .padding(style.trackPadding)
        .backgroundPreferenceValue(OdeSpaceIconFramePreference.self) { anchors in
            if let selectionPresentation {
                GeometryReader { geometry in
                    PlatformSpacePickerPresentation(
                        presentation: selectionPresentation,
                        style: style,
                        spaces: spaces.map(\.identity),
                        selectedSpaceID: selectedSpaceID,
                        frames: anchors.mapValues { geometry[$0] },
                        selectionTint: selectionTint
                    )
                }
            }
        }
        .background {
            OdeSpaceIconPickerShape(style: style)
                .fill(.primary.opacity(style.trackFillOpacity))
        }
        .overlay {
            OdeSpaceIconPickerShape(style: style)
                .strokeBorder(
                    .primary.opacity(style.trackBorderOpacity),
                    lineWidth: OdeLayout.hairline / 2
                )
        }
        .fixedSize(horizontal: true, vertical: false)
        .background {
            #if os(macOS)
                if moveSpace != nil {
                    BrowserSpacePickerAutoscroll(
                        viewport: reorderViewport,
                        pointer: reorder.sourceID == nil ? nil : reorder.pointer
                    ) { offset in
                        guard reorder.sourceID != nil else { return }
                        frames = frames.mapValues { $0.offsetBy(dx: offset, dy: 0) }
                        reorder.contentMoved(by: offset, ids: spaces.map(\.id), frames: frames)
                    }
                }
            #endif
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: spaces.map(\.id))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Space")
        .odeAccessibilityIdentifier(accessibilityIdentifier)
    }

    @ViewBuilder private func reorderableButton(_ space: Space) -> some View {
        if let moveSpace {
            let lifted = reorder.sourceID == space.id
            spaceButton(space)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                } action: {
                    guard reorder.sourceID == nil else { return }
                    frames[space.id] = $0
                }
                .offset(reorder.offset(for: space.id, ids: spaces.map(\.id), frames: frames))
                .scaleEffect(lifted ? 1.08 : 1)
                .shadow(color: .black.opacity(lifted ? 0.25 : 0), radius: 4, y: 2)
                .animation(
                    reduceMotion || lifted ? nil : OdeMotion.dragSource,
                    value: reorder.targetID
                )
                .modifier(
                    BrowserPlatformSidebarReorderLiftGesture { start, pointer in
                        reorder.update(
                            source: space.id, ids: spaces.map(\.id), frames: frames, start: start, pointer: pointer,
                            viewport: reorderViewport)
                    } released: {
                        guard reorder.sourceID == space.id else { return }
                        if let move = reorder.end() { moveSpace(move.source, move.target) }
                    }
                )
                #if os(macOS)
                    .accessibilityHint("Select this Space, or drag to reorder")
                #else
                    .accessibilityHint("Touch and hold for options to reorder Spaces")
                #endif
                .modifier(
                    OdeSpaceIconPickerMenu(
                        spaceID: space.id, spaceIDs: spaces.map(\.id), moveSpace: moveSpace,
                        panelSpaceID: $panelSpaceID))
        } else {
            spaceButton(space)
        }
    }

    private func spaceButton(_ space: Space) -> some View {
        let identity = space.identity
        let isSelected = space.id == selectedSpaceID
        let tint = selectionTint ?? identity.branding.primaryColor.color
        let accessibilityValue = accessibilityValue(
            isSelected: isSelected,
            requiresAuthentication: identity.requiresAuthentication
        )

        return Button {
            selectSpace(space.id)
        } label: {
            segmentContent(space)
                .frame(
                    width: segmentSize.width,
                    height: segmentSize.height
                )
                .contentShape(.rect)
                .background {
                    if isSelected && selectionPresentation == nil {
                        OdeSpaceIconPickerShape(style: style)
                            .fill((style.tintsSelection ? tint : Color.primary).opacity(style.selectionFillOpacity))
                            .overlay {
                                OdeSpaceIconPickerShape(style: style)
                                    .strokeBorder(
                                        style.tintsSelection
                                            ? tint.mix(with: .primary, by: OdeSpaceIconPickerMetrics.strokeLift)
                                            : .clear,
                                        lineWidth: OdeSpaceIconPickerMetrics.selectionStroke)
                            }
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: identity.name))
        .accessibilityValue(Text(accessibilityValue))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(identity.name)
        .id(space.id)
        .anchorPreference(key: OdeSpaceIconFramePreference.self, value: .bounds) { anchor in
            selectionPresentation == nil ? [:] : [space.id: anchor]
        }
    }

    private func accessibilityValue(
        isSelected: Bool,
        requiresAuthentication: Bool
    ) -> LocalizedStringResource {
        switch (isSelected, requiresAuthentication) {
        case (true, true):
            "Selected, Private Space"
        case (true, false):
            "Selected, Open Space"
        case (false, true):
            "Private Space"
        case (false, false):
            "Open Space"
        }
    }
}

/// These anchors change with icon layout, not with native scroll or page motion.
private struct OdeSpaceIconFramePreference: PreferenceKey {
    static var defaultValue: [UUID: Anchor<CGRect>] { [:] }

    static func reduce(
        value: inout [UUID: Anchor<CGRect>],
        nextValue: () -> [UUID: Anchor<CGRect>]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// What a right-click on a Space offers: in a window that gives Spaces a
/// quick panel, that panel, anchored to the Space's icon, which keeps moving
/// the Space left and right; elsewhere, a menu that moves it.
private struct OdeSpaceIconPickerMenu: ViewModifier {
    let spaceID: UUID
    let spaceIDs: [UUID]
    let moveSpace: (UUID, UUID) -> Void
    @Binding var panelSpaceID: UUID?

    @Environment(\.browserSpaceQuickPanel) private var quickPanel

    func body(content: Content) -> some View {
        #if os(macOS)
            if let quickPanel, let space = quickPanel.browser.spaceModel(spaceID) {
                content
                    .onSecondaryClick { panelSpaceID = spaceID }
                    .popover(
                        isPresented: Binding(
                            get: { panelSpaceID == spaceID }, set: { if !$0 { panelSpaceID = nil } }),
                        arrowEdge: .top
                    ) {
                        BrowserSpaceQuickPanel(
                            space: space, host: quickPanel, moveLeft: move(by: -1), moveRight: move(by: 1),
                            dismiss: { panelSpaceID = nil })
                    }
            } else {
                menu(content)
            }
        #else
            menu(content)
        #endif
    }

    private func move(by offset: Int) -> (() -> Void)? {
        guard let index = spaceIDs.firstIndex(of: spaceID), spaceIDs.indices.contains(index + offset) else {
            return nil
        }
        let target = spaceIDs[index + offset]
        return { moveSpace(spaceID, target) }
    }

    private func menu(_ content: Content) -> some View {
        content.contextMenu {
            Group {
                Button("Move Left", systemImage: "arrow.left") { move(by: -1)?() }
                    .disabled(move(by: -1) == nil)
                Button("Move Right", systemImage: "arrow.right") { move(by: 1)?() }
                    .disabled(move(by: 1) == nil)
            }
            .odeMenuActionLabelStyle()
        }
    }
}
