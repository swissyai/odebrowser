import AppKit
import UniformTypeIdentifiers
import XCTest

@testable import Ode

final class BrowserDownloadFileTransferTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ode-download-transfer-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testOnlyAFinishedFileStillOnDiskIsHandedOver() throws {
        let file = folder.appending(path: "Trail photo.png")
        try Data([0x89, 0x50]).write(to: file)
        let profileID = UUID()

        let finished = DownloadState.fixture(profileID: profileID, destination: file, progress: 1, phase: .finished)
        XCTAssertEqual(finished.savedFileURL(), file)
        XCTAssertFalse(finished.isSavedFileMissing())

        let downloading = DownloadState.fixture(profileID: profileID, destination: file, phase: .downloading)
        XCTAssertNil(downloading.savedFileURL())
        XCTAssertFalse(downloading.isSavedFileMissing())

        let failed = DownloadState.fixture(profileID: profileID, destination: file, phase: .failed)
        XCTAssertNil(failed.savedFileURL())

        try FileManager.default.removeItem(at: file)
        XCTAssertNil(finished.savedFileURL())
        XCTAssertTrue(finished.isSavedFileMissing())

        let web = DownloadState.fixture(
            profileID: profileID, destination: URL(string: "https://example.com/file.png"), phase: .finished)
        XCTAssertNil(web.savedFileURL { _ in true })
        XCTAssertFalse(web.isSavedFileMissing { _ in true })
    }

    @MainActor
    func testDraggingAFileCarriesItsFileURLAndName() async throws {
        let file = folder.appending(path: "Quarterly report.pdf")
        try Data("%PDF-1.4".utf8).write(to: file)

        let item = BrowserDownloadFileTransfer.dragItem(for: file)

        XCTAssertEqual(item.suggestedName, "Quarterly report.pdf")
        XCTAssertTrue(item.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        let loaded: URL? = await withCheckedContinuation { continuation in
            _ = item.loadObject(ofClass: NSURL.self) { object, _ in
                continuation.resume(returning: (object as? NSURL) as URL?)
            }
        }
        XCTAssertEqual(loaded?.standardizedFileURL, file.standardizedFileURL)
    }

    @MainActor
    func testDraggingAFileCarriesBothFileURLAndContentTypeRepresentation() async throws {
        let pdf = folder.appending(path: "Summary.pdf")
        let pdfData = Data("%PDF-1.4".utf8)
        try pdfData.write(to: pdf)

        let png = folder.appending(path: "Capture.png")
        let pngData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try pngData.write(to: png)

        let textFile = folder.appending(path: "Notes.txt")
        let textData = Data("readme".utf8)
        try textData.write(to: textFile)

        let cases: [(url: URL, type: UTType, bytes: Data)] = [
            (pdf, .pdf, pdfData),
            (png, .png, pngData),
            (textFile, .plainText, textData),
        ]

        for entry in cases {
            let item = BrowserDownloadFileTransfer.dragItem(for: entry.url)
            XCTAssertEqual(item.registeredTypeIdentifiers.first, UTType.fileURL.identifier)
            XCTAssertTrue(item.hasItemConformingToTypeIdentifier(entry.type.identifier))

            let loadedURL: URL? = await withCheckedContinuation { continuation in
                _ = item.loadObject(ofClass: NSURL.self) { object, _ in
                    continuation.resume(returning: (object as? NSURL) as URL?)
                }
            }
            XCTAssertEqual(loadedURL?.standardizedFileURL, entry.url.standardizedFileURL)

            let inPlaceResult: (url: URL?, inPlace: Bool) = await withCheckedContinuation { continuation in
                _ = item.loadInPlaceFileRepresentation(forTypeIdentifier: entry.type.identifier) { url, inPlace, _ in
                    continuation.resume(returning: (url, inPlace))
                }
            }
            XCTAssertTrue(inPlaceResult.inPlace)
            XCTAssertEqual(inPlaceResult.url?.standardizedFileURL, entry.url.standardizedFileURL)

            let loadedData: Data? = await withCheckedContinuation { continuation in
                _ = item.loadDataRepresentation(forTypeIdentifier: entry.type.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            XCTAssertEqual(loadedData, entry.bytes)
        }

        let extensionless = folder.appending(path: "README")
        try textData.write(to: extensionless)
        let extensionlessItem = BrowserDownloadFileTransfer.dragItem(for: extensionless)
        XCTAssertEqual(extensionlessItem.registeredTypeIdentifiers.first, UTType.fileURL.identifier)
        XCTAssertTrue(extensionlessItem.hasItemConformingToTypeIdentifier(UTType.data.identifier))
        let extensionlessURL: URL? = await withCheckedContinuation { continuation in
            _ = extensionlessItem.loadObject(ofClass: NSURL.self) { object, _ in
                continuation.resume(returning: (object as? NSURL) as URL?)
            }
        }
        XCTAssertEqual(extensionlessURL?.standardizedFileURL, extensionless.standardizedFileURL)
    }

    @MainActor
    func testDraggingADownloadOnlyOffersFinishedFilesPresentOnDisk() throws {
        let file = folder.appending(path: "Archive.zip")
        try Data("zip".utf8).write(to: file)
        let profileID = UUID()

        let finished = DownloadState.fixture(profileID: profileID, destination: file, progress: 1, phase: .finished)
        XCTAssertNotNil(BrowserDownloadFileTransfer.dragItem(for: finished))

        for phase in [DownloadPhase.preparing, .downloading, .failed, .canceled, .blockedAutomaticDownload] {
            let unready = DownloadState.fixture(profileID: profileID, destination: file, phase: phase)
            XCTAssertNil(BrowserDownloadFileTransfer.dragItem(for: unready))
        }

        let remote = DownloadState.fixture(
            profileID: profileID,
            destination: URL(string: "https://example.com/Archive.zip"),
            phase: .finished
        )
        XCTAssertNil(BrowserDownloadFileTransfer.dragItem(for: remote))

        try FileManager.default.removeItem(at: file)
        XCTAssertNil(BrowserDownloadFileTransfer.dragItem(for: finished))
    }

    @MainActor
    func testMissingFilesAreNotOfferedForDragOrCopy() throws {
        let missing = folder.appending(path: "Missing.png")
        let dragProvider = BrowserDownloadFileTransfer.dragItem(for: missing)
        XCTAssertTrue(dragProvider.registeredTypeIdentifiers.isEmpty)

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ode-missing-test-\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("kept", forType: .string)

        XCTAssertFalse(BrowserDownloadFileTransfer.copy(missing, to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "kept")
    }

    @MainActor
    func testCopyingAFilePutsItOnThePasteboardAsFinderDoes() throws {
        let file = folder.appending(path: "Meeting notes.txt")
        try Data("notes".utf8).write(to: file)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ode-test-\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("earlier", forType: .string)

        XCTAssertTrue(BrowserDownloadFileTransfer.copy(file, to: pasteboard))

        XCTAssertNil(pasteboard.string(forType: .string))
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(urls?.map(\.standardizedFileURL), [file.standardizedFileURL])
        XCTAssertTrue(pasteboard.types?.contains(.fileURL) ?? false)
    }
}
