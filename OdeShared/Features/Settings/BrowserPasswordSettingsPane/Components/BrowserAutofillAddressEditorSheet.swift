import SwiftUI

/// Sheet for adding or editing a per-Space saved address.
struct BrowserAutofillAddressEditorSheet: View {
    // MARK: - Variables

    let request: BrowserAutofillAddressEditorRequest
    let save: (AutofillAddressDescriptor) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var label: String
    @State private var fullName: String
    @State private var streetLine1: String
    @State private var streetLine2: String
    @State private var city: String
    @State private var region: String
    @State private var postalCode: String
    @State private var countryCode: String
    @State private var phone: String
    @State private var email: String
    @State private var isSaving = false

    private var canSave: Bool {
        let fields = [fullName, streetLine1, city, email, phone]
        return !isSaving && fields.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    // MARK: - Initializers

    init(
        request: BrowserAutofillAddressEditorRequest,
        save: @escaping (AutofillAddressDescriptor) async -> Bool
    ) {
        self.request = request
        self.save = save
        let existing = request.existing
        _label = State(initialValue: existing?.label ?? "")
        _fullName = State(initialValue: existing?.fullName ?? "")
        _streetLine1 = State(initialValue: existing?.streetLine1 ?? "")
        _streetLine2 = State(initialValue: existing?.streetLine2 ?? "")
        _city = State(initialValue: existing?.city ?? "")
        _region = State(initialValue: existing?.region ?? "")
        _postalCode = State(initialValue: existing?.postalCode ?? "")
        _countryCode = State(initialValue: existing?.countryCode ?? "")
        _phone = State(initialValue: existing?.phone ?? "")
        _email = State(initialValue: existing?.email ?? "")
    }

    // MARK: - Actions - View

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    TextField("Label (e.g. Home, Work)", text: $label)
                    TextField("Full Name", text: $fullName)
                    TextField("Email", text: $email)
                    TextField("Phone", text: $phone)
                }
                Section("Address") {
                    TextField("Street Address", text: $streetLine1)
                    TextField("Apartment, Suite, Unit", text: $streetLine2)
                    TextField("City", text: $city)
                    TextField("State / Region", text: $region)
                    TextField("Postal Code", text: $postalCode)
                    TextField("Country Code (e.g. US, GB)", text: $countryCode)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(request.existing == nil ? "Add Address" : "Edit Address")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { submit() }
                        .disabled(!canSave)
                }
            }
        }
        #if os(macOS)
            .frame(minWidth: 420, minHeight: 440)
        #endif
    }

    // MARK: - Actions - Saving

    private func submit() {
        isSaving = true
        let descriptor = AutofillAddressDescriptor(
            id: request.existing?.id ?? UUID(),
            spaceID: request.existing?.spaceID ?? request.spaceID,
            label: label.trimmingCharacters(in: .whitespacesAndNewlines),
            fullName: fullName.trimmingCharacters(in: .whitespacesAndNewlines),
            streetLine1: streetLine1.trimmingCharacters(in: .whitespacesAndNewlines),
            streetLine2: streetLine2.trimmingCharacters(in: .whitespacesAndNewlines),
            city: city.trimmingCharacters(in: .whitespacesAndNewlines),
            region: region.trimmingCharacters(in: .whitespacesAndNewlines),
            postalCode: postalCode.trimmingCharacters(in: .whitespacesAndNewlines),
            countryCode: countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
            phone: phone.trimmingCharacters(in: .whitespacesAndNewlines),
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: request.existing?.createdAt ?? .now,
            updatedAt: .now,
            isSynchronizable: request.existing?.isSynchronizable ?? false
        )
        Task { @MainActor in
            defer { isSaving = false }
            if await save(descriptor) {
                dismiss()
            }
        }
    }
}
