import Foundation
import Observation

/// The images tabs wear, by tab. The bytes are native assets the core never
/// sees: it records only which tab wears which image. The issuer of a command
/// offers the images it holds, and each session change places, keeps, copies
/// or drops them by the rules its record documents. Each tab's image is
/// observed on its own, so a new favicon redraws only its tab, and each is
/// stored before it is announced; see `BrowserStoreFirstObservable`.
@MainActor
@Observable
final class FaviconAssets {
    // MARK: - Types

    /// The images the issuer of a command holds: `assigned` for the tab the
    /// core tells to adopt the image its page reported, `placed`, by tab, for
    /// the tabs the command places that had none, and `imported`, by the
    /// position of each Space an import brings, the images of that Space's
    /// tabs, open or archived.
    struct Offer {
        var assigned: Data?
        var placed: [UUID: Data] = [:]
        var imported: [[UUID: Data]] = []
    }

    /// An image a tab wears, with the fingerprint of its bytes, taken once
    /// when the image is set so a view compares images without reading them.
    struct Image: Equatable {
        let data: Data
        let identity: BrowserFaviconPayloadIdentity

        init(_ data: Data) {
            self.init(data: data, identity: BrowserFaviconPayloadIdentity(hashing: data))
        }

        /// An image whose fingerprint was already taken.
        init(data: Data, identity: BrowserFaviconPayloadIdentity) {
            self.data = data
            self.identity = identity
        }

        static func == (lhs: Image, rhs: Image) -> Bool {
            lhs.identity == rhs.identity
        }
    }

    /// One tab's image, observed on its own.
    @MainActor
    @Observable
    fileprivate final class Slot: BrowserStoreFirstObservable {
        var image: Image? {
            get { observed(\.imageStorage, as: \.image) }
            set { publish(newValue, into: \.imageStorage, as: \.image) }
        }
        @ObservationIgnored private var imageStorage: Image?

        var data: Data? { image?.data }

        init(data: Data?) {
            imageStorage = data.map(Image.init)
        }
    }

    // MARK: - Variables

    @ObservationIgnored private var slots: [UUID: Slot] = [:]
    /// The offer of the command whose changes are being applied, by workspace.
    @ObservationIgnored private var offers: [UUID: Offer] = [:]
    /// Tabs a change of the batch being applied removed, whose images stay
    /// for a later change that places them again.
    @ObservationIgnored private var detached: Set<UUID> = []
    /// Counts the tabs that gained an image without a slot of their own, so
    /// the readers of a tab the read model does not hold yet hear when it
    /// gains one. Every tab a change places gets a slot, even an empty one,
    /// so a tab the read model holds is observed through its slot alone and
    /// an image another tab gains never redraws it.
    private var additions: Int {
        get { observed(\.additionsStorage, as: \.additions) }
        set { publish(newValue, into: \.additionsStorage, as: \.additions) }
    }
    @ObservationIgnored private var additionsStorage = 0
    /// Hands over the image a page reported, which leaves the store that kept
    /// it until a tab adopted it.
    @ObservationIgnored var takePageImage: (UUID) -> Data? = { _ in nil }
    /// Where the images of the one workspace whose session the core keeps in
    /// its file are kept beside that file, or nil for a core that keeps
    /// nothing.
    @ObservationIgnored private var keeper: (workspaceID: UUID, store: any BrowserFaviconStoring)?
    /// The open tabs of the kept workspace whose images `keeper` last took,
    /// each with the fingerprint of the image it wore then, or none.
    @ObservationIgnored private var kept: [UUID: BrowserFaviconPayloadIdentity?] = [:]

    /// Which open tabs have already been checked against `keeper?.store` (or
    /// explicitly cleared after attachment), so missing favicons hit disk once
    /// and cleared icons do not reload stale bytes from disk.
    @ObservationIgnored private var attemptedStoreLoads: Set<UUID> = []

    // MARK: - Actions - Reading

    /// The image the tab wears, or nil when it wears none.
    func image(of tabID: UUID) -> Data? {
        icon(of: tabID)?.data
    }

    /// The image the tab wears with its fingerprint, or nil when it wears
    /// none. Reading it observes only the tab's own slot.
    func icon(of tabID: UUID) -> Image? {
        guard let slot = slots[tabID] else {
            _ = additions
            return nil
        }
        return slot.image
    }

    /// The image the tab wears, loading it once from the kept disk store on
    /// first display if not already in memory. Reading it observes only the
    /// tab's own slot.
    func displayIcon(of tabID: UUID) -> Image? {
        if let existing = slots[tabID]?.image {
            return existing
        }
        if !attemptedStoreLoads.contains(tabID), let keeper {
            attemptedStoreLoads.insert(tabID)
            if let data = keeper.store.favicon(tabID: tabID) {
                let loaded = Image(data)
                if let slot = slots[tabID] {
                    slot.image = loaded
                } else {
                    slots[tabID] = Slot(data: data)
                }
                if kept.index(forKey: tabID) != nil {
                    kept.updateValue(loaded.identity, forKey: tabID)
                }
                return slots[tabID]?.image
            }
        }
        guard let slot = slots[tabID] else {
            _ = additions
            return nil
        }
        return slot.image
    }

    /// Whether the tab already has a favicon in memory or stored on disk,
    /// without reading its bytes.
    func hasIcon(of tabID: UUID) -> Bool {
        if slots[tabID]?.image != nil {
            return true
        }
        guard !attemptedStoreLoads.contains(tabID), let store = keeper?.store else {
            return false
        }
        return store.hasFavicon(tabID: tabID)
    }

    // MARK: - Actions - Keeping

    /// Keeps the images of `workspace`'s open tabs in `store` from now on,
    /// following each batch that changes its session. The images of every
    /// tab it does not hold open go from the store at once.
    func keep(_ workspace: WorkspaceModel, in store: any BrowserFaviconStoring) {
        if let keeper, keeper.workspaceID == workspace.id, keeper.store === store { return }
        keeper = (workspace.id, store)
        kept = [:]
        attemptedStoreLoads.removeAll()
        keepImages(of: workspace, pruning: true)
    }

    /// Brings the kept images in line with `workspace`, when it is the kept
    /// one: an open tab whose image changed since the store last took it is
    /// written, and the images of tabs it no longer holds open go, or with
    /// `pruning` the images of every tab it does not hold open.
    func keepImages(of workspace: WorkspaceModel, pruning: Bool = false) {
        guard let keeper, keeper.workspaceID == workspace.id else { return }
        var open: [UUID: BrowserFaviconPayloadIdentity?] = [:]
        for space in workspace.spaces.models {
            for tab in space.tabs.models {
                let icon = slots[tab.id]?.image
                open.updateValue(icon?.identity, forKey: tab.id)
                if let previous = kept[tab.id], previous == icon?.identity { continue }
                keeper.store.reconcile(icon?.data, tabID: tab.id)
            }
        }
        if pruning || kept.keys.contains(where: { open.index(forKey: $0) == nil }) {
            keeper.store.pruneFavicons(keeping: Set(open.keys))
        }
        kept = open
    }

    // MARK: - Actions - Offers

    /// Holds the images the issuer of a command in `workspaceID` offers until
    /// it withdraws them, once the core's changes for the command are applied.
    func offer(_ offer: Offer, in workspaceID: UUID) {
        offers[workspaceID] = offer
    }

    func withdrawOffer(in workspaceID: UUID) {
        offers[workspaceID] = nil
    }

    // MARK: - Actions - Changes

    /// Tabs a change placed where they were not before: each keeps the image
    /// it wore, even one a change earlier in the batch removed, and a tab that
    /// wore none takes the one the issuer offered, or an empty slot.
    func place(_ tabIDs: some Sequence<UUID>, in workspaceID: UUID) {
        let offer = offers[workspaceID]
        for tabID in tabIDs {
            let wasDetached = detached.remove(tabID) != nil
            guard slots[tabID]?.data == nil else { continue }
            if let offered = offer?.placed[tabID] {
                setImage(offered, of: tabID)
            } else if wasDetached {
                _ = displayIcon(of: tabID)
            } else {
                setImage(nil, of: tabID)
            }
        }
    }

    /// Images the platform kept before its session reached the read model,
    /// such as the ones a launch reads from disk: each tab `holds` names that
    /// wears none takes its own.
    func adopt(_ images: [UUID: Data], holding holds: (UUID) -> Bool) {
        for (tabID, data) in images where slots[tabID]?.data == nil && holds(tabID) {
            setImage(data, of: tabID)
        }
    }

    /// Tabs a change removed keep their images until the batch ends.
    func detach(_ tabIDs: some Sequence<UUID>) {
        detached.formUnion(tabIDs)
    }

    /// A copy shows the image its source wears, or the one offered for it.
    func copy(_ sourceTabID: UUID, to copyTabID: UUID, in workspaceID: UUID) {
        setImage(
            displayIcon(of: sourceTabID)?.data ?? offers[workspaceID]?.placed[sourceTabID],
            of: copyTabID)
    }

    /// Each tab an import placed wears the image its issuer offered for the
    /// tab it came from. Every image is read before any is set.
    func place(imported tabs: [ImportedTab], in workspaceID: UUID) {
        let offered = offers[workspaceID]?.imported ?? []
        let images = tabs.map { tab in
            (tab.tabID, offered.indices.contains(tab.source) ? offered[tab.source][tab.sourceTabID] : nil)
        }
        for (tabID, image) in images {
            detached.remove(tabID)
            setImage(image, of: tabID)
        }
    }

    /// A tab told to adopt an image wears the one `pageID` reported, which
    /// moves here from the page's store, or with no page the one its command's
    /// issuer offered, and keeps its own when neither holds one; one told not
    /// to adopt wears none.
    func assign(adopts: Bool, to tabID: UUID, in workspaceID: UUID, from pageID: UUID?) {
        guard adopts else {
            attemptedStoreLoads.insert(tabID)
            setImage(nil, of: tabID)
            return
        }
        let offered = if let pageID { takePageImage(pageID) } else { offers[workspaceID]?.assigned }
        if let offered { setImage(offered, of: tabID) }
    }

    /// The batch ended: a removed tab that `holds` says no workspace holds
    /// any longer loses its image; one still held in another workspace keeps
    /// any stored image in memory before the kept store prunes it.
    func finishBatch(holding holds: (UUID) -> Bool) {
        for tabID in detached {
            if holds(tabID) {
                if slots[tabID]?.image == nil { _ = displayIcon(of: tabID) }
            } else {
                slots.removeValue(forKey: tabID)?.image = nil
            }
        }
        detached.removeAll()
    }

    /// Evicts non-presented in-memory favicon payloads when backed by a disk
    /// store so offscreen icons reload lazily from disk under memory pressure.
    func relieveMemoryPressure(keepingPresented presented: Set<UUID>) {
        guard keeper?.store is BrowserFaviconFileStore else { return }
        for (tabID, slot) in slots where !presented.contains(tabID) {
            slot.image = nil
            attemptedStoreLoads.remove(tabID)
        }
    }

    private func setImage(_ data: Data?, of tabID: UUID) {
        if let slot = slots[tabID] {
            guard slot.data != data else { return }
            slot.image = data.map(Image.init)
        } else {
            slots[tabID] = Slot(data: data)
            if data != nil { additions &+= 1 }
        }
    }
}

extension FaviconAssets: BrowserStoreFirstObservable {}
