import Observation
import SwiftUI

@MainActor
protocol BrowserCommandPaletteCardImagePresenting: AnyObject {
    var isShowingCardImage: Bool { get }
}

/// The pictures cards show, fetched with the card before it appears and
/// kept for the session by address, so a card draws its picture at once and
/// never fetches while it shows.
@MainActor
@Observable
final class BrowserCommandPaletteCardImages {
    private struct WeakPresenter {
        weak var value: (any BrowserCommandPaletteCardImagePresenting)?
    }

    // MARK: - Static Variables

    static let shared = BrowserCommandPaletteCardImages()

    /// The most pictures kept.
    private static let capacity = 32

    // MARK: - Variables

    private var images: [String: Image] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var presenters: [ObjectIdentifier: WeakPresenter] = [:]

    var cachedImageCount: Int { images.count }

    // MARK: - Actions - Keeping

    func beginPresentation(_ presenter: any BrowserCommandPaletteCardImagePresenting) {
        presenters[ObjectIdentifier(presenter)] = WeakPresenter(value: presenter)
    }

    func endPresentation(_ presenter: any BrowserCommandPaletteCardImagePresenting) {
        presenters[ObjectIdentifier(presenter)] = nil
        if !hasVisibleCardImage {
            removeAll()
        }
    }

    func relieveMemoryPressure() {
        if !hasVisibleCardImage {
            removeAll()
        }
    }

    private var hasVisibleCardImage: Bool {
        presenters = presenters.filter { $0.value.value != nil }
        return presenters.values.contains { $0.value?.isShowingCardImage == true }
    }

    func removeAll() {
        images.removeAll()
        order.removeAll()
    }

    /// The picture kept for `address`, or nil.
    func image(for address: String) -> Image? { images[address] }

    /// Keeps the picture `data` holds for `address`, answering whether it
    /// was one.
    @discardableResult
    func keep(_ data: Data, for address: String) -> Bool {
        #if os(macOS)
            guard let picture = NSImage(data: data) else { return false }
            let image = Image(nsImage: picture)
        #else
            guard let picture = UIImage(data: data) else { return false }
            let image = Image(uiImage: picture)
        #endif
        if images[address] == nil { order.append(address) }
        images[address] = image
        while order.count > Self.capacity { images[order.removeFirst()] = nil }
        return true
    }
}
