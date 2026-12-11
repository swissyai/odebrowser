import Foundation

/// A recent screenshot file on this Mac shown in the Library's Screenshots
/// surface.
struct BrowserRecentScreenshot: Hashable, Identifiable, Sendable {
    // MARK: - Variables

    let url: URL
    let filename: String
    let capturedAt: Date
    let fileSize: Int64?

    var id: URL { url.standardizedFileURL }

    // MARK: - Initializers

    init(
        url: URL,
        filename: String? = nil,
        capturedAt: Date,
        fileSize: Int64? = nil
    ) {
        self.url = url
        self.filename = filename ?? url.lastPathComponent
        self.capturedAt = capturedAt
        self.fileSize = fileSize
    }

    // MARK: - Actions - Search

    /// Whether a search for `query` finds the screenshot by filename: an empty
    /// search finds every screenshot.
    func matches(_ query: String) -> Bool {
        query.isEmpty || filename.localizedStandardContains(query)
    }
}
