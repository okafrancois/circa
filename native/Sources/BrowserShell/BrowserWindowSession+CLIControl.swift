import BrowserCore
import Foundation

public extension BrowserWindowSession {
    /// Opens a tab for the command-line control in `spaceID` (the active Space when nil), in
    /// command order, and returns it once its surface is recorded.
    ///
    /// With `activate`, the window shows `spaceID` and selects the new tab. Otherwise the tab is
    /// created in the background: the window's visible Space and selected tab never change, even
    /// when `spaceID` is another Space. The tab gets a live surface in its Space's profile at once.
    func openTabForControl(url: URL, spaceID: SpaceID?, activate: Bool,
                           beforeFirstLoad: ((Surface) -> Void)? = nil) -> Task<BrowserTab?, Never> {
        enqueueControl(kind: #function, fallback: nil) { session in
            let originalSpaceID = session.activeContext?.spaceID
            let target = spaceID ?? originalSpaceID
            if let target, target != originalSpaceID {
                let catalog = await session.store.catalogSnapshot()
                guard catalog.spaces.contains(where: { $0.id == target }) else { return nil }
                if !activate { return try await session.openBackgroundTab(url: url, inInactiveSpace: target, beforeFirstLoad: beforeFirstLoad) }
                try await session.withAdoptedContext { context in
                    try Task.checkCancellation()
                    session.install(try await session.store.activateSpace(target, from: context))
                }
                guard !session.isClosed, session.activeContext?.spaceID == target else { return nil }
            }
            try Task.checkCancellation()
            var created: BrowserTab?
            try await session.createTab(url: url, activate: activate, onCreate: { created = $0 }, beforeFirstLoad: beforeFirstLoad)
            return created
        }
    }

    /// The live surface of an occurrence of this window, created when the tab has none (never
    /// loaded, or suspended), in any Space. Creation records the surface in the occurrence's
    /// profile and starts loading `url`; the visible Space and the selected tab never change.
    /// The load has only started when this returns.
    func materializeSurfaceForControl(occurrenceID: TabOccurrenceID, spaceID: SpaceID, url: URL) async -> Surface? {
        let materialized = enqueueControl(kind: #function, fallback: false) { session in
            guard try await session.validatedContext(adoptingOrganizationChanges: true) != nil,
                  session.modelOccurrenceAuthorities[occurrenceID]?.spaceID == spaceID else { return false }
            if session.surfaces[occurrenceID] != nil { return true }
            try Task.checkCancellation()
            guard let authority = session.modelOccurrenceAuthorities[occurrenceID], session.transits[occurrenceID] == nil,
                  let surface = session.recordBackgroundSurface(occurrenceID, authority: authority, url: url) else { return false }
            session.onChange?()
            session.startBackgroundSurface(surface, occurrenceID: occurrenceID, url: url)
            return true
        }
        guard await materialized.controlValue, !isClosed else { return nil }
        return surfaces[occurrenceID]
    }

    /// Closes a tab of this window in any Space without showing that Space or changing the selected
    /// tab of the visible Space. A live tab closes through its surface; a tab without one is removed
    /// from the model. True once the occurrence left the window. Cancelling the returned task before
    /// its turn in the command queue leaves the tab open.
    func closeTabForControl(tabID: TabID, occurrenceID: TabOccurrenceID, spaceID: SpaceID) -> Task<Bool, Never> {
        if let surface = surfaces[occurrenceID] {
            return closeOwnedSurface(surface)
        }
        return enqueueControl(kind: #function, fallback: false) { session in
            guard session.modelOccurrenceAuthorities[occurrenceID]?.spaceID == spaceID else { return false }
            if session.activeContext?.spaceID == spaceID {
                try await session.withAdoptedContext { context in
                    try Task.checkCancellation()
                    session.install(try await session.store.closeTabs([tabID], from: context))
                }
            } else {
                guard let (_, state) = try await session.inInactiveSpace(spaceID, { context in
                    _ = try await session.store.closeTabs([tabID], from: context)
                }) else { return false }
                session.install(state)
            }
            return !session.isClosed && session.modelOccurrenceAuthorities[occurrenceID] == nil
        }
    }

    /// Shows a Space, and then selects `tabID` when given, in command order. Nothing happens when
    /// the caller is cancelled before the window's queue reaches the command.
    func showForControl(spaceID: SpaceID, tabID: TabID? = nil) async {
        await enqueueControl(kind: #function, fallback: ()) { session in
            if session.activeContext?.spaceID != spaceID {
                try await session.withAdoptedContext { context in
                    try Task.checkCancellation()
                    session.install(try await session.store.activateSpace(spaceID, from: context))
                }
            }
            guard let tabID, !session.isClosed, session.activeContext?.spaceID == spaceID else { return }
            try Task.checkCancellation()
            session.selectTab(tabID)
        }.controlValue
    }
}

public extension Task where Failure == Never {
    /// The value of a queued command, cancelling the command when the waiting request is cancelled:
    /// queued commands are unstructured tasks, which a cancelled caller would otherwise not reach.
    var controlValue: Success {
        get async {
            await withTaskCancellationHandler { await value } onCancel: { cancel() }
        }
    }
}

extension BrowserWindowSession {
    /// Runs `body` in command order and reports its value; errors reach `onError`. A command whose
    /// task was cancelled before its turn does nothing, and `body` checks again before each effect.
    func enqueueControl<Value>(
        kind: String, fallback: Value, _ body: @escaping @MainActor (BrowserWindowSession) async throws -> Value
    ) -> Task<Value, Never> {
        guard !isClosed else { return Task { fallback } }
        pendingCommandCount += 1
        let diagnostic = trackCommand(kind: kind)
        let previous = pending
        let task = Task<Value, Never> { [self] in
            defer { pendingCommandCount -= 1 }
            defer { diagnostic.finish() }
            await previous?.value
            activeCommandDiagnostic = diagnostic
            diagnostic.step = "model-or-surface-publication"
            guard !isClosed, !Task.isCancelled else { return fallback }
            do { return try await body(self) } catch is CancellationError {
                return fallback
            } catch {
                if !isClosed { onError?(error) }
                return fallback
            }
        }
        pending = Task { _ = await task.value }
        return task
    }

    /// Applies `body` to the store with `spaceID` as the window's model Space, then restores the
    /// original Space before installing anything: the window only ever renders its original Space
    /// and selection. Returns the body's value and the installed state.
    func inInactiveSpace<Value>(
        _ spaceID: SpaceID, _ body: (BrowserContext) async throws -> Value
    ) async throws -> (Value, BrowserWindowState)? {
        guard let current = try await validatedContext(adoptingOrganizationChanges: true),
              let windowID, current.spaceID != spaceID else { return nil }
        let original = current.spaceID
        try Task.checkCancellation()
        // From here on the original Space is always restored, even for a cancelled request.
        try await store.activateSpace(spaceID, in: windowID)
        let value: Value
        do {
            try Task.checkCancellation()
            value = try await body(try await store.captureContext(in: windowID))
        } catch {
            try? await store.activateSpace(original, in: windowID)
            if !isClosed, let state = try? await store.captureWindowState(in: windowID), !isClosed { install(state) }
            throw error
        }
        try await store.activateSpace(original, in: windowID)
        let state = try await store.captureWindowState(in: windowID)
        guard !isClosed else { return nil }
        return (value, state)
    }

    /// Creates a background tab in an inactive Space and gives it a live surface in that Space's
    /// profile, without changing the visible Space or selection.
    func openBackgroundTab(url: URL, inInactiveSpace spaceID: SpaceID,
                           beforeFirstLoad: ((Surface) -> Void)?) async throws -> BrowserTab? {
        guard let (tab, state) = try await inInactiveSpace(spaceID, { context in
            try await store.openTabAndCaptureDelivery(url: url, from: context, activate: false)
        }) else { return nil }
        // Ownership is recorded before installation, so the published state already lists the
        // surface; the load starts once that state is visible.
        let surface = state.occurrenceAuthorities[tab.occurrenceID].flatMap {
            recordBackgroundSurface(tab.occurrenceID, authority: $0, url: url)
        }
        install(state)
        if let surface, !isClosed, surfaces[tab.occurrenceID] === surface {
            beforeFirstLoad?(surface)
            startBackgroundSurface(surface, occurrenceID: tab.occurrenceID, url: url)
        }
        return isClosed ? nil : tab
    }

    /// Creates and records a factory surface for an occurrence outside the visible selection.
    func recordBackgroundSurface(_ occurrenceID: TabOccurrenceID, authority: BrowserOccurrenceAuthority, url: URL) -> Surface? {
        guard !isClosed, surfaces[occurrenceID] == nil else { return surfaces[occurrenceID] }
        guard let surface = makeSurface(authority.profileID, url) else {
            if !isClosed { onError?(BrowserWindowSessionError.surfaceUnavailable) }
            return nil
        }
        guard BrowserSurfaceProvenance.registerFactorySurface(surface, for: self) else {
            if !isClosed { onError?(BrowserWindowSessionError.surfaceNotOwned) }
            return nil
        }
        guard !isClosed else { disposeSurface(surface); return nil }
        record(surface, as: occurrenceID, authority: authority)
        if let tabID = occurrenceTabIDs[occurrenceID] { surface.setSidebarInputTabID(tabID) }
        return surface
    }

    func startBackgroundSurface(_ surface: Surface, occurrenceID: TabOccurrenceID, url: URL) {
        guard !isClosed, surfaces[occurrenceID] === surface else { return }
        if let tabID = occurrenceTabIDs[occurrenceID] { surface.setSidebarInputTabID(tabID) }
        startSurface?(surface, url)
    }
}
