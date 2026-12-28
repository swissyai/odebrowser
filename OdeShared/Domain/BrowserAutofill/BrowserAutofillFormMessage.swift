import Foundation

// MARK: - Types

/// The event a message from Ode's isolated autofill content world names.
struct BrowserAutofillFormEvent: Hashable, Sendable {
    // MARK: - Static Variables

    static let focus = Self(name: "focus", requiresTrusted: true)
    static let fieldGeometry = Self(name: "fieldGeometry", requiresTrusted: false)
    static let dismiss = Self(name: "dismiss", requiresTrusted: false)

    static let all: [Self] = [focus, fieldGeometry, dismiss]

    // MARK: - Variables

    let name: String
    let requiresTrusted: Bool

    // MARK: - Initializers

    private init(name: String, requiresTrusted: Bool) {
        self.name = name
        self.requiresTrusted = requiresTrusted
    }

    // MARK: - Actions - Lookup

    static func named(_ name: String?) -> Self? {
        guard let name else { return nil }
        return all.first { $0.name == name }
    }
}

/// A narrowly validated message from Ode's isolated autofill content world.
/// Carries only form structure metadata (never field values).
struct BrowserAutofillFormMessage: Equatable, Sendable, Decodable {
    // MARK: - Static Variables

    static let contractVersion = 1
    private static let maximumFormIDLength = 256

    // MARK: - Variables

    let event: BrowserAutofillFormEvent
    let kind: AutofillKind?
    let formID: String?
    let isTrustedUserEvent: Bool
    let fieldRect: BrowserCredentialFieldRect?

    private enum CodingKeys: String, CodingKey {
        case version
        case event
        case kind
        case formID
        case trusted
        case fieldRect
    }

    // MARK: - Initializers

    init?(body: Any) {
        guard JSONSerialization.isValidJSONObject(body),
            let data = try? JSONSerialization.data(withJSONObject: body),
            let message = try? JSONDecoder().decode(Self.self, from: data)
        else {
            return nil
        }
        self = message
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Int.self, forKey: .version) == Self.contractVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .version, in: container, debugDescription: "Unsupported autofill message version."
            )
        }
        let rawEvent = try container.decode(String.self, forKey: .event)
        guard let event = BrowserAutofillFormEvent.named(rawEvent) else {
            throw DecodingError.dataCorruptedError(
                forKey: .event, in: container, debugDescription: "Unknown autofill event."
            )
        }
        let rawKind = try container.decodeIfPresent(String.self, forKey: .kind)
        let kind = rawKind.flatMap(AutofillKind.named)
        if rawKind != nil && kind == nil {
            throw DecodingError.dataCorruptedError(
                forKey: .kind, in: container, debugDescription: "Unknown autofill kind."
            )
        }
        let formID = Self.nonemptyString(.formID, in: container, maximumLength: Self.maximumFormIDLength)
        let trusted = (try? container.decodeIfPresent(Bool.self, forKey: .trusted)) ?? false
        let fieldRect = try? container.decodeIfPresent(BrowserCredentialFieldRect.self, forKey: .fieldRect)

        if event == .focus, formID == nil || kind == nil {
            throw DecodingError.dataCorruptedError(
                forKey: .event, in: container, debugDescription: "Focus message missing formID or kind."
            )
        }
        if event == .fieldGeometry, formID == nil || fieldRect == nil {
            throw DecodingError.dataCorruptedError(
                forKey: .event, in: container, debugDescription: "Field geometry message missing formID or fieldRect."
            )
        }

        self.event = event
        self.kind = kind
        self.formID = formID
        isTrustedUserEvent = trusted
        self.fieldRect = fieldRect
    }

    // MARK: - Actions - Decoding

    private static func nonemptyString(
        _ key: CodingKeys,
        in container: KeyedDecodingContainer<CodingKeys>,
        maximumLength: Int
    ) -> String? {
        guard let value = try? container.decodeIfPresent(String.self, forKey: key) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximumLength else { return nil }
        return trimmed
    }
}
