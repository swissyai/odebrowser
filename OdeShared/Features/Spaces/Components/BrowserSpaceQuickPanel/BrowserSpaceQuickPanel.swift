import SwiftUI

/// The small panel a right-click on a Space at the bottom of the sidebar
/// opens: the Space's name, editable in place, beside its icon; a row of the
/// Space colors; a row of common icons with the way into the full editor;
/// and, set apart, removing the Space, which asks in the same panel first.
/// It edits the Space through the same bindings as its Appearance settings.
struct BrowserSpaceQuickPanel: View {
    // MARK: - Static Variables

    static let width: CGFloat = 260
    /// The icons the panel offers before the full editor, chosen to cover the
    /// Spaces people make most: themselves, work, home, study, play, errands.
    static let commonSymbols: [(symbol: String, label: LocalizedStringResource)] = [
        ("person.fill", "Person"), ("briefcase.fill", "Briefcase"), ("house.fill", "House"),
        ("book.closed.fill", "Book"), ("gamecontroller.fill", "Game controller"), ("cart.fill", "Cart"),
    ]

    // MARK: - Variables

    let space: SpaceModel
    let host: BrowserSpaceQuickPanelHost
    var moveLeft: (() -> Void)?
    var moveRight: (() -> Void)?
    /// Opens on the removal's confirmation, as a harness draws it.
    var startsConfirmingRemoval = false
    let dismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var draftName = ""
    @State private var isConfirmingRemoval = false
    @State private var isRemoving = false
    @State private var removalFailure: String?
    @FocusState private var isNameFocused: Bool

    // MARK: - Actions - Presentation

    var body: some View {
        VStack(alignment: .leading, spacing: OdeSpacing.small) {
            nameRow
            colorRow
            iconRow
            removal
                .padding(.top, OdeSpacing.medium)
        }
        .padding(OdeSpacing.medium)
        .frame(width: Self.width, alignment: .leading)
        .background(ground)
        .spaceColorRoles(for: space.settings.look)
        .onAppear {
            draftName = space.settings.name
            isConfirmingRemoval = startsConfirmingRemoval
        }
        .onDisappear(perform: commitName)
        #if os(macOS)
            .onExitCommand(perform: dismiss)
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(space.settings.name) Space"))
        .accessibilityIdentifier("space-quick-panel")
    }

    /// Ode's surface in the Space's own tint, as its sidebar wears it.
    private var ground: Color {
        SpaceColorRoles(
            space.settings.look.colorInputs, colorScheme: colorScheme, increasedContrast: contrast == .increased
        ).sidebar.color
    }

    // MARK: - Rows

    private var nameRow: some View {
        HStack(spacing: OdeSpacing.small) {
            BrowserSpaceIcon(symbol: space.settings.symbol, branding: space.settings.look, size: 22)
                .accessibilityHidden(true)
            TextField("Space name", text: $draftName)
                .textFieldStyle(.plain)
                .font(.headline)
                .focused($isNameFocused)
                .onSubmit(commitName)
                .accessibilityLabel("Space name")
                .accessibilityIdentifier("space-quick-panel-name")
            if moveLeft != nil || moveRight != nil {
                moveButton("Move Left", symbol: "chevron.left", action: moveLeft)
                moveButton("Move Right", symbol: "chevron.right", action: moveRight)
            }
        }
    }

    private func moveButton(_ title: LocalizedStringResource, symbol: String, action: (() -> Void)?) -> some View {
        Button {
            action?()
        } label: {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(OdeChromeButtonStyle(controlSize: nil))
        .disabled(action == nil)
        .help(Text(title))
        .accessibilityLabel(Text(title))
    }

    private var colorRow: some View {
        HStack(spacing: 2) {
            ForEach(SpaceColorPreset.all, id: \.self) { preset in
                let isWorn = SpaceColorPreset.worn(by: space.settings.look) == preset
                Button {
                    branding.editorUpdate {
                        $0.colors = ColorPalette(colors: [preset.swatch])
                        $0.hasCustomAppearance = true
                    }
                } label: {
                    Circle()
                        .fill(preset.swatch.color)
                        .frame(width: 16, height: 16)
                        .padding(2)
                        .overlay {
                            Circle().strokeBorder(isWorn ? Color.primary : .clear, lineWidth: 1.5)
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(preset.title))
                .accessibilityAddTraits(isWorn ? .isSelected : [])
                .accessibilityIdentifier("space-quick-panel-color-\(preset.name)")
            }
        }
    }

    private var iconRow: some View {
        HStack(spacing: 2) {
            ForEach(Self.commonSymbols, id: \.symbol) { choice in
                let isWorn = space.settings.symbol == choice.symbol
                Button {
                    wearIcon(choice.symbol)
                } label: {
                    Image(systemName: choice.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                        .background {
                            if isWorn {
                                RoundedRectangle(cornerRadius: OdeCornerScale.control, style: .continuous)
                                    .fill(SpaceRoleStyle.accentText.opacity(0.18))
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(isWorn ? AnyShapeStyle(SpaceRoleStyle.accentText) : AnyShapeStyle(SpaceRoleStyle.text))
                .accessibilityLabel(Text(choice.label))
                .accessibilityAddTraits(isWorn ? .isSelected : [])
            }
            Spacer(minLength: 0)
            Button {
                host.openEditor(BrowserSpaceRuntimeAssignment(space: space))
                dismiss()
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(OdeChromeButtonStyle(controlSize: nil))
            .help("More icons and Space settings")
            .accessibilityLabel("More icons and Space settings")
            .accessibilityIdentifier("space-quick-panel-more")
        }
    }

    // MARK: - Removing

    @ViewBuilder
    private var removal: some View {
        if isConfirmingRemoval {
            VStack(alignment: .leading, spacing: OdeSpacing.small) {
                Text(BrowserSpaceQuickPanelRemoval.explanation(for: space, in: host.browser))
                    .font(.callout)
                    .foregroundStyle(SpaceRoleStyle.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let removalFailure {
                    Text(removalFailure).font(.callout).foregroundStyle(SpaceRoleStyle.dangerText)
                }
                HStack {
                    Button {
                        isConfirmingRemoval = false
                    } label: {
                        Text("Cancel").padding(.horizontal, 12).frame(minHeight: 28).contentShape(.rect)
                    }
                    .buttonStyle(OdeChromeButtonStyle(controlSize: nil, showsRestingFill: true))
                    .keyboardShortcut(.cancelAction)
                    .disabled(isRemoving)
                    Spacer()
                    Button(isRemoving ? "Removing…" : "Remove", role: .destructive, action: remove)
                        .spaceAccentButton()
                        .disabled(isRemoving)
                        .accessibilityLabel("Remove Space")
                        .accessibilityIdentifier("space-quick-panel-remove-confirm")
                }
                .controlSize(.regular)
            }
            .accessibilityElement(children: .contain)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Button(role: .destructive) {
                    removalFailure = nil
                    isConfirmingRemoval = true
                } label: {
                    Label("Remove Space…", systemImage: "trash")
                }
                .buttonStyle(.plain)
                .foregroundStyle(blocker == nil ? AnyShapeStyle(SpaceRoleStyle.dangerText) : AnyShapeStyle(.tertiary))
                .disabled(blocker != nil)
                .accessibilityIdentifier("space-quick-panel-remove")
                if let blocker {
                    Text(blocker).font(.caption).foregroundStyle(SpaceRoleStyle.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Why the Space cannot be removed here, or nil when it can.
    private var blocker: String? {
        BrowserSpaceQuickPanelRemoval.blocker(for: space, in: host.browser, canErase: host.dataDeleter != nil)
    }

    private func remove() {
        guard let dataDeleter = host.dataDeleter,
            let plan = BrowserSpaceDeletionPlan(BrowserSpaceDeletionRequest(spaceID: space.id), in: host.browser)
        else { return }
        isRemoving = true
        Task { @MainActor in
            defer { isRemoving = false }
            do {
                try await plan.run(in: host.browser, successor: nil, dataDeleter: dataDeleter)
                dismiss()
            } catch {
                removalFailure = String(localized: "Ode couldn’t remove this Space: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Editing

    private var branding: Binding<SpaceBranding> {
        host.browser.spaceBrandingBinding(in: space)
    }

    private func commitName() {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != space.settings.name else { return }
        host.browser.spaceNameBinding(in: space).wrappedValue = name
    }

    /// Gives the Space `symbol` as its icon, as the full editor does.
    private func wearIcon(_ symbol: String) {
        host.browser.spaceSymbolBinding(in: space).wrappedValue = symbol
        if space.settings.look.iconStyle != .simpleSymbol {
            branding.editorUpdate {
                $0.iconStyle = .simpleSymbol
                $0.hasCustomAppearance = true
            }
        }
    }
}

/// What removing a Space from its panel does, in plain words, and why it
/// sometimes cannot.
@MainActor
enum BrowserSpaceQuickPanelRemoval {
    /// Why `space` cannot be removed from its panel, or nil when it can.
    static func blocker(for space: SpaceModel, in browser: BrowserStore, canErase: Bool) -> String? {
        if browser.isPrivateBrowsing { return String(localized: "A private window keeps its one Space.") }
        if browser.spaceModels.count <= 1 { return String(localized: "Ode needs at least one Space.") }
        if !canErase { return String(localized: "Remove this Space from its Settings.") }
        return nil
    }

    /// What will happen, said before it does.
    static func explanation(for space: SpaceModel, in browser: BrowserStore) -> String {
        let name = space.settings.name
        let tabs = space.tabs.models.filter { $0.surface != .startPage }.count
        let heirName =
            BrowserSpaceDeletionPlan.heir(of: space, in: browser)?.settings.name ?? String(localized: "the next Space")
        let moving: String
        switch tabs {
        case 0: moving = String(localized: "It has no tabs to keep.")
        case 1:
            moving = String(localized: "Its one tab moves to the Archive of “\(heirName)”, where you can reopen it.")
        default:
            moving = String(
                localized: "Its \(tabs) tabs move to the Archive of “\(heirName)”, where you can reopen them.")
        }
        let data: String
        if browser.isSubSpace(space) {
            data = String(localized: "Its group keeps its sign-ins, history and passwords.")
        } else if browser.groupMembers(of: space).count > 1 {
            data = String(localized: "“\(heirName)” takes over its group’s sign-ins, history and passwords.")
        } else {
            data = String(
                localized: "Its sign-ins, history, passwords and site data are deleted. Downloaded files stay.")
        }
        return String(localized: "Remove “\(name)”? \(moving) \(data)")
    }
}
