import Foundation

enum BrowserUtilityPresentation {
    static let noResultsTitle: LocalizedStringResource = "No Results"
    static let noFilteredItemsDescription: LocalizedStringResource =
        "No items match the selected filter."
    static func historyVisits(
        host: String,
        count: Int
    ) -> LocalizedStringResource {
        "\(host) · \(max(count, 0)) visits"
    }

    /// A history row's line under its title led by where what the page
    /// played stood, in whole minutes as the Command Bar says it, so a narrow
    /// list keeps it: "23 of 48 min · netflix.com".
    static func historyPlayed(_ line: String, played: PlayedProgress) -> LocalizedStringResource {
        let minutes = max(1, Int((played.duration / 60).rounded()))
        let stood = min(minutes, Int((max(played.position, 0) / 60).rounded(.down)))
        return "\(stood) of \(minutes) min · \(line)"
    }
}
