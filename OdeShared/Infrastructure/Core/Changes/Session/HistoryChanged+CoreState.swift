import Foundation

extension HistoryChanged {
    @MainActor func apply(to state: CoreState) {
        state.space(spaceID, in: workspaceID)?.apply(self)
        state.touch(workspaceID)
    }

    @MainActor func apply(to core: OdeCore, in batch: inout CoreChangeBatch) {
        apply(to: core.state)
        if !removed.isEmpty {
            batch.historyRemovalSpaces.append((workspaceID: workspaceID, spaceID: spaceID))
        }
    }
}
