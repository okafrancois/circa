import BrowserCore
import Foundation

public extension BrowserWindowSession {
    /// Opens a tab for the command-line control in `spaceID` (the active Space when nil), in
    /// command order, and returns it once its surface is recorded.
    ///
    /// A background tab (`activate == false`) in the active Space is created without changing the
    /// selection. In another Space, the window switches to that Space to create the tab in its
    /// profile, then switches back: the new tab keeps its live surface, because an inactive Space
    /// retains the surfaces it owns.
    func openTabForControl(url: URL, spaceID: SpaceID?, activate: Bool) -> Task<BrowserTab?, Never> {
        guard !isClosed else { return Task { nil } }
        pendingCommandCount += 1
        let diagnostic = trackCommand(kind: #function)
        let previous = pending
        let opening = Task<BrowserTab?, Never> { [self] in
            defer { pendingCommandCount -= 1 }
            defer { diagnostic.finish() }
            await previous?.value
            activeCommandDiagnostic = diagnostic
            diagnostic.step = "model-or-surface-publication"
            guard !isClosed else { return nil }
            var created: BrowserTab?
            do {
                let originalSpaceID = activeContext?.spaceID
                if let spaceID, spaceID != originalSpaceID {
                    let catalog = await store.catalogSnapshot()
                    guard catalog.spaces.contains(where: { $0.id == spaceID }) else { return nil }
                    try await withAdoptedContext { context in
                        let state = try await store.activateSpace(spaceID, from: context)
                        install(state)
                    }
                    guard !isClosed, activeContext?.spaceID == spaceID else { return nil }
                }
                try await createTab(url: url, activate: activate, onCreate: { created = $0 })
                if !activate, let originalSpaceID, !isClosed, activeContext?.spaceID != originalSpaceID {
                    try await withAdoptedContext { context in
                        let state = try await store.activateSpace(originalSpaceID, from: context)
                        install(state)
                    }
                }
            } catch {
                if !isClosed { onError?(error) }
            }
            return created
        }
        pending = Task { _ = await opening.value }
        return opening
    }
}
