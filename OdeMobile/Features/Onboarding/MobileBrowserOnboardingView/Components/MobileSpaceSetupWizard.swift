import SwiftUI

/// The core holds the draft; these are only the two transient presentations
/// of it. Finishing remains the host's typed, authorized setup operation.
struct MobileSpaceSetupWizard: View {
    // MARK: - Types

    private enum Step { case appearance, lesson }

    // MARK: - Variables

    let setup: BrowserManualSetupModel
    @Binding var selectedSpaceID: UUID?
    var errorMessage: String?
    let back: () -> Void
    let finish: () -> Void
    @State private var step: Step = .appearance

    private var draft: SetupDraftSpace? { setup.space(selectedSpaceID) }
    private var branding: SpaceBranding { draft?.customization.branding ?? SpaceColorPreset.azure.branding }

    // MARK: - Actions - Presentation

    var body: some View {
        VStack(spacing: 0) {
            if let draft {
                topBar
                if step == .appearance {
                    VStack(alignment: .leading, spacing: OdeSpacing.extraSmall) {
                        Text("Make it yours")
                            .font(.largeTitle.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        Text("Name your first Space and choose a color.")
                            .font(.subheadline)
                            .foregroundStyle(SpaceRoleStyle.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 6)

                    BrowserMobileSpaceAppearanceWorkspace(
                        branding: setup.brandingBinding(for: draft.spaceID),
                        symbol: setup.symbolBinding(for: draft.spaceID),
                        name: setup.nameBinding(for: draft.spaceID),
                        spacePicker: spacePicker(for: draft.spaceID), defersDetails: true
                    )
                    .id(draft.spaceID)
                    footer
                } else {
                    VStack(spacing: 0) {
                        ScrollView {
                            BrowserOnboardingTabLesson(branding: branding)
                                .frame(maxWidth: 560)
                                .padding(20)
                                .frame(maxWidth: .infinity)
                        }
                        footer
                    }
                }
            } else {
                ContentUnavailableView("Create your first Space", systemImage: "square.grid.2x2")
                Button("Add Space", action: addSpace).buttonStyle(.odePrimary)
                footer
            }
        }
        .background { BrowserSpaceBannerBackground(branding: branding, surface: .window) }
        .spaceColorRoles(for: branding)
        .onAppear { setup.repairSelection($selectedSpaceID) }
        .onChange(of: setup.spaces.map(\.spaceID)) { _, _ in setup.repairSelection($selectedSpaceID) }
    }

    private var topBar: some View {
        HStack {
            Button {
                if step == .appearance { back() } else { step = .appearance }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(SpaceRoleStyle.text)
                    .frame(width: OdeLayout.minimumHitTarget, height: OdeLayout.minimumHitTarget)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay {
                        Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")

            Spacer()

            HStack(spacing: 6) {
                Capsule()
                    .fill(SpaceRoleStyle.text.opacity(step == .appearance ? 0.85 : 0.22))
                    .frame(width: step == .appearance ? 22 : 8, height: 5)
                Capsule()
                    .fill(SpaceRoleStyle.text.opacity(step == .lesson ? 0.85 : 0.22))
                    .frame(width: step == .lesson ? 22 : 8, height: 5)
            }
            .animation(OdeMotion.selection, value: step)
            .accessibilityHidden(true)

            Spacer()

            if step == .appearance {
                Button(action: finish) {
                    Text("Open Ode")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SpaceRoleStyle.secondaryText)
                        .lineLimit(1)
                        .frame(minHeight: OdeLayout.minimumHitTarget)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.plain)
                .disabled(draft == nil)
            } else {
                Color.clear
                    .frame(width: OdeLayout.minimumHitTarget, height: OdeLayout.minimumHitTarget)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private var footer: some View {
        VStack(alignment: .center, spacing: OdeSpacing.small) {
            if let message = errorMessage ?? setup.errorMessage {
                Text(message)
                    .foregroundStyle(SpaceRoleStyle.dangerText)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                if step == .appearance {
                    step = .lesson
                } else {
                    finish()
                }
            } label: {
                HStack(spacing: OdeSpacing.small) {
                    Text(step == .appearance ? "Continue" : "Open Ode")
                        .lineLimit(1)
                    Image(systemName: "arrow.right")
                        .font(.body.weight(.semibold))
                }
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.odePrimary)
            .controlSize(.large)
            .disabled(draft == nil)
            .accessibilityIdentifier("space-setup-continue")
        }
        .frame(maxWidth: MobileOnboardingLayout.pageActionsMaximumWidth)
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Actions - Spaces

    private func addSpace() {
        if let added = setup.addSpace() { selectedSpaceID = added }
        step = .appearance
    }

    private func spacePicker(for spaceID: UUID) -> BrowserSpaceCustomizationPicker {
        BrowserSpaceCustomizationPicker(
            spaces: setup.previewSpaces,
            selectedSpaceID: spaceID,
            selectSpace: {
                selectedSpaceID = $0
                setup.errorMessage = nil
                step = .appearance
            },
            moveSpace: { setup.moveSpace($0, to: $1) }, addSpace: addSpace,
            removeSpace: setup.space(spaceID)?.isNew == true
                ? {
                    setup.removeSpace(spaceID)
                    setup.repairSelection($selectedSpaceID)
                } : nil)
    }
}
