import CoreServices
import Foundation

// MARK: - Types

struct BrowserMacScreenshotCandidate: Hashable, Sendable {
    let url: URL
    let capturedAt: Date
    let fileSize: Int64?
    let isScreenCapture: Bool
}

enum BrowserMacScreenshotFolderScanResult: Equatable, Sendable {
    case loaded([BrowserRecentScreenshot])
    case accessDenied(URL)
    case unavailable
}

/// Discovers, validates, normalizes, and merges macOS `kMDItemIsScreenCapture`
/// screenshots locally without background telemetry.
enum BrowserMacScreenshotDiscovery {
    // MARK: - Static Variables

    static let maxResults = 100
    static let screenCaptureMetadataKey = "kMDItemIsScreenCapture"
    static let screenCaptureExtendedAttribute = "com.apple.metadata:kMDItemIsScreenCapture"
    static let metadataContentCreationDateKey = "kMDItemContentCreationDate"

    private static let scanKeys: [URLResourceKey] = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isHiddenKey,
        .creationDateKey,
        .contentModificationDateKey,
        .fileSizeKey,
    ]

    // MARK: - Actions - Metadata

    /// Whether macOS marked the file at `url` as a screen capture
    /// (`kMDItemIsScreenCapture == 1`).
    nonisolated static func isScreenCaptureFile(at url: URL) -> Bool {
        guard url.isFileURL else { return false }
        if let xattrResult = readScreenCaptureExtendedAttribute(at: url) {
            return xattrResult
        }
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else {
            return false
        }
        let value = MDItemCopyAttribute(item, screenCaptureMetadataKey as CFString)
        return isTruthyFlag(value)
    }

    nonisolated private static func readScreenCaptureExtendedAttribute(at url: URL) -> Bool? {
        let size = getxattr(url.path, screenCaptureExtendedAttribute, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let bytesRead = data.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return -1 }
            return getxattr(url.path, screenCaptureExtendedAttribute, baseAddress, size, 0, 0)
        }
        guard bytesRead > 0 else { return nil }
        let slice = bytesRead == size ? data : data.prefix(bytesRead)
        guard let plist = try? PropertyListSerialization.propertyList(from: slice, options: [], format: nil) else {
            return nil
        }
        return isTruthyFlag(plist)
    }

    nonisolated private static func isTruthyFlag(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }

    // MARK: - Actions - Scanning

    nonisolated static func scanFolder(
        _ folderURL: URL,
        maxCount: Int = maxResults,
        isScreenCapture: (URL) -> Bool = isScreenCaptureFile(at:)
    ) -> BrowserMacScreenshotFolderScanResult {
        guard folderURL.isFileURL else { return .unavailable }
        let scoped = folderURL.startAccessingSecurityScopedResource()
        defer { if scoped { folderURL.stopAccessingSecurityScopedResource() } }

        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: scanKeys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
        } catch {
            return isAccessDeniedError(error) ? .accessDenied(folderURL) : .unavailable
        }

        var candidates: [BrowserMacScreenshotCandidate] = []
        candidates.reserveCapacity(min(entries.count, maxCount))
        for fileURL in entries {
            guard !Task.isCancelled else { return .unavailable }
            let values = try? fileURL.resourceValues(forKeys: Set(scanKeys))
            guard values?.isHidden != true,
                values?.isDirectory != true,
                values?.isRegularFile != false,
                isScreenCapture(fileURL)
            else { continue }
            let capturedAt = values?.creationDate ?? values?.contentModificationDate ?? .distantPast
            let fileSize = values?.fileSize.map(Int64.init)
            candidates.append(
                BrowserMacScreenshotCandidate(
                    url: fileURL,
                    capturedAt: capturedAt,
                    fileSize: fileSize,
                    isScreenCapture: true
                )
            )
        }
        return .loaded(normalize(candidates, maxCount: maxCount))
    }

    nonisolated private static func isAccessDeniedError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoPermissionError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && (nsError.code == Int(EACCES) || nsError.code == Int(EPERM)) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isAccessDeniedError(underlying)
        }
        return false
    }

    // MARK: - Actions - Normalization

    nonisolated static func normalize(
        _ candidates: [BrowserMacScreenshotCandidate],
        maxCount: Int = maxResults,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
        isDirectory: (URL) -> Bool = defaultIsDirectory
    ) -> [BrowserRecentScreenshot] {
        guard maxCount > 0 else { return [] }
        var deduplicated: [URL: BrowserRecentScreenshot] = [:]
        for candidate in candidates {
            let url = candidate.url
            guard candidate.isScreenCapture,
                url.isFileURL,
                !url.lastPathComponent.hasPrefix("."),
                !url.pathComponents.contains(".Trash"),
                fileExists(url),
                !isDirectory(url)
            else { continue }

            let key = url.standardizedFileURL
            let screenshot = BrowserRecentScreenshot(
                url: url,
                capturedAt: candidate.capturedAt,
                fileSize: candidate.fileSize
            )
            if let existing = deduplicated[key] {
                deduplicated[key] = preferred(existing, screenshot)
            } else {
                deduplicated[key] = screenshot
            }
        }

        let sorted = deduplicated.values.sorted { lhs, rhs in
            if lhs.capturedAt != rhs.capturedAt {
                return lhs.capturedAt > rhs.capturedAt
            }
            return lhs.url.path < rhs.url.path
        }
        return Array(sorted.prefix(maxCount))
    }

    nonisolated static func merge(
        spotlight: [BrowserRecentScreenshot],
        folder: [BrowserRecentScreenshot],
        maxCount: Int = maxResults,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
        isDirectory: (URL) -> Bool = defaultIsDirectory
    ) -> [BrowserRecentScreenshot] {
        let combined = (spotlight + folder).map { screenshot in
            BrowserMacScreenshotCandidate(
                url: screenshot.url,
                capturedAt: screenshot.capturedAt,
                fileSize: screenshot.fileSize,
                isScreenCapture: true
            )
        }
        return normalize(combined, maxCount: maxCount, fileExists: fileExists, isDirectory: isDirectory)
    }

    nonisolated private static func preferred(
        _ lhs: BrowserRecentScreenshot,
        _ rhs: BrowserRecentScreenshot
    ) -> BrowserRecentScreenshot {
        let primary = rhs.capturedAt > lhs.capturedAt ? rhs : lhs
        let secondary = rhs.capturedAt > lhs.capturedAt ? lhs : rhs
        return BrowserRecentScreenshot(
            url: primary.url,
            filename: primary.filename,
            capturedAt: primary.capturedAt,
            fileSize: primary.fileSize ?? secondary.fileSize
        )
    }

    nonisolated private static func defaultIsDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }
}
