import AppKit
import UniformTypeIdentifiers

/// Hands a finished download's file or screenshot to other apps as Finder hands
/// over a file: as its file URL (`public.file-url`) and content type file
/// representation, so Finder copies it, and Mail, Slack, Messages or a page's
/// upload field take it as an attachment.
@MainActor
enum BrowserDownloadFileTransfer {
    // MARK: - Actions - Dragging

    /// The content type of `fileURL`, falling back to filename extension and `.data`.
    static func contentType(for fileURL: URL) -> UTType {
        if let resourceType = try? fileURL.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return resourceType
        }
        if !fileURL.pathExtension.isEmpty, let extensionType = UTType(filenameExtension: fileURL.pathExtension) {
            return extensionType
        }
        return .data
    }

    /// What dragging the file at `fileURL` out of Ode carries. Returns an empty
    /// provider when `fileURL` is not an existing file on disk.
    static func dragItem(
        for fileURL: URL,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> NSItemProvider {
        guard fileURL.isFileURL, fileExists(fileURL) else { return NSItemProvider() }
        let provider = NSItemProvider(object: fileURL as NSURL)
        provider.suggestedName = fileURL.lastPathComponent
        let fileType = contentType(for: fileURL)
        if !provider.hasItemConformingToTypeIdentifier(fileType.identifier) {
            provider.registerFileRepresentation(
                forTypeIdentifier: fileType.identifier,
                fileOptions: .openInPlace,
                visibility: .all
            ) { completion in
                guard FileManager.default.fileExists(atPath: fileURL.path) else {
                    completion(nil, false, CocoaError(.fileNoSuchFile))
                    return nil
                }
                completion(fileURL, true, nil)
                return nil
            }
        }
        return provider
    }

    /// What dragging `download`'s finished file out of Ode carries, or `nil`
    /// when the download is not complete or its file is missing on disk.
    static func dragItem(
        for download: DownloadState,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> NSItemProvider? {
        guard let fileURL = download.savedFileURL(fileExists: fileExists) else { return nil }
        return dragItem(for: fileURL, fileExists: fileExists)
    }

    // MARK: - Actions - Copying

    /// Puts the file at `fileURL` on `pasteboard`, as Finder's Copy does.
    @discardableResult
    static func copy(
        _ fileURL: URL,
        to pasteboard: NSPasteboard = .general,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> Bool {
        guard fileURL.isFileURL, fileExists(fileURL) else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([fileURL as NSURL])
    }
}
