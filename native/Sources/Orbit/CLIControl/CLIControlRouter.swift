import AppKit
import BrowserCore
import BrowserEngine
import BrowserShell
import Foundation

/// Answers command-line control requests against the application's non-private windows.
///
/// Private windows are never listed, matched or targeted: inventory comes from the main store's
/// session document, which never holds them, and live windows are filtered again by kind. No
/// method can change whether command-line control is allowed.
///
/// Page operations act only on documents `BrowserCLIControlPolicy` allows. The address is judged
/// before a surface is created, once it exists, between steps, and by the surface itself around
/// every call into the page. Turning control off cancels the request's task: cancellation is
/// checked after every suspension and before every effect.
/// The engine surface of this build; every engine surface implements `BrowserCLIControlSurface`.
typealias CLIControlSurface = ActiveEngine.Surface
typealias ControlSurface = CLIControlSurface

@MainActor
final class CLIControlRouter {
    weak var app: OrbitApplication?
    var socketPath: () -> String = { "" }
    let appVersion: String
    let bundleID: String
    /// Tabs claimed by named command-line sessions.
    let sessions = CLIControlSessionRegistry()

    // Reserve disjoint ranges before crossing into a renderer. Concurrent snapshots, even in
    // different tabs, cannot reissue a previous document's refs during this controller's lifetime.
    private var nextElementID = 1
    var temporarySessions: [String: BrowserCLIIsolation] = [:]
    var changingIsolation = false
    var limitMarker: URL?
    var limit: CLIControlLimit?
    var activeRequests = 0
    var diffs = CLIControlDiffCache()

    init(app: OrbitApplication?, appVersion: String, bundleID: String) {
        self.app = app
        self.appVersion = appVersion
        self.bundleID = bundleID
    }

    static let defaultTimeoutMs = 15_000
    static let maximumTimeoutMs = CLIControlCatalog.maximumTimeoutMs
    static let defaultReadChars = 12_000
    static let maximumReadChars = CLIControlCatalog.maximumReadChars

    // MARK: Dispatch

    func handle(_ request: CLIControlRequest) async -> CLIControlResponse {
        activeRequests += 1
        defer { activeRequests -= 1 }
        do {
            try Task.checkCancellation()
            guard let method = CLIControlMethod(rawValue: request.method), let descriptor = CLIControlCatalog.byName[request.method] else {
                throw CLIControlErrorBody(.methodNotFound, "Unknown method.")
            }
            var values = request.params ?? [:]
            if descriptor.properties["tab"] != nil, values["tab"] == nil { values["tab"] = values.removeValue(forKey: "id") }
            try descriptor.validate(values)
            try limit?.authorize(method)
            let policy = limit
            // Pin a scoped request to the resolved occurrence across suspension and selection changes.
            let scoped = policy != nil && descriptor.properties["tab"] != nil && method != .accessLimit
            if scoped {
                let (tab, _) = try await resolveTab(CLIControlParams(values))
                values["tab"] = .string(tab.occurrenceID.rawValue.uuidString)
            }
            let result = try await BrowserCLIControlPolicy.$requestAllowsURL.withValue({ policy?.allowsURL($0) ?? true }) {
                try await dispatch(method, CLIControlParams(values))
            }
            try Task.checkCancellation()
            try policy?.authorize(method)
            if scoped, method != .tabsClose, result["event"] != "closed", !(method == .tabsClick && result["closed"] == true) {
                _ = try await resolveTab(CLIControlParams(values))
            }
            return .success(id: request.id, result: result)
        } catch let error as CLIControlErrorBody {
            return CLIControlResponse(id: request.id, error: error)
        } catch let error as BrowserCLIControlError {
            return CLIControlResponse(id: request.id, error: Self.errorBody(error))
        } catch is CancellationError {
            return .failure(id: request.id, .controlDisabled, "The request was cancelled.")
        } catch {
            return .failure(id: request.id, .internalError, String(describing: error))
        }
    }

    static func errorBody(_ error: BrowserCLIControlError) -> CLIControlErrorBody {
        switch error {
        case .restrictedPage: CLIControlErrorBody(.restrictedPage, error.errorDescription ?? "Restricted page")
        case .dialogOpen: CLIControlErrorBody(.dialogOpen, error.errorDescription ?? "Dialog open")
        case .executionTimeout: CLIControlErrorBody(.timeout, error.errorDescription ?? "Execution timed out")
        case .javascriptException(let message): CLIControlErrorBody(.pageException, message)
        default: CLIControlErrorBody(.internalError, error.errorDescription ?? "Page operation failed")
        }
    }

    private func dispatch(_ method: CLIControlMethod, _ params: CLIControlParams) async throws -> CLIControlJSONValue {
        switch method {
        case .hello: return try hello(params)
        case .methods: return try methods(params)
        case .status:
            if limit != nil { return try hello(CLIControlParams([:])) }
            return try await status()
        case .spacesList: return try await listSpaces()
        case .spacesActivate: return try await activateSpace(params)
        case .windowsList: return try await listWindows()
        case .tabsList: return try await listTabs(params)
        case .tabsOpen: return try await openTab(params)
        case .tabsActivate: return try await activateTab(params)
        case .tabsClose: return try await closeTab(params)
        case .tabsNavigate: return try await navigateTab(params)
        case .tabsReload, .tabsBack, .tabsForward: return try await history(method.rawValue, params)
        case .tabsWait: return try await waitTab(params)
        case .tabsRead: return try await readTab(params)
        case .tabsSnapshot: return try await snapshotTab(params)
        case .tabsHover: return try await hoverTab(params)
        case .tabsDrag: return try await dragTab(params)
        case .tabsFrame: return try await frameTab(params)
        case .tabsClick: return try await clickTab(params)
        case .tabsFill: return try await fillTab(params)
        case .tabsType: return try await typeTab(params)
        case .tabsPress: return try await pressTab(params)
        case .tabsDialog: return try await dialogTab(params)
        case .tabsEval: return try await evalTab(params)
        case .tabsViewport: return try await viewportTab(params)
        case .tabsScreenshot: return try await screenshotTab(params)
        case .tabsClaim: return try await claimTab(params)
        case .tabsRelease: return try await releaseTab(params)
        case .sessionsList: return try await listSessions()
        case .sessionsClose: return try await closeSession(params)
        case .tabsFind: return try await snapshotTab(params, find: true)
        case .tabsGet, .tabsIs: return try await inspectTab(params, predicate: method == .tabsIs)
        case .tabsPdf: return try await pdfTab(params)
        case .tabsNetwork: return try await networkTab(params)
        case .tabsDownloads: return downloads(try await resolveTab(params).0)
        case .tabsWatch: return try await watchTab(params)
        case .accessLimit: return try await limitAccess(params)
        case .accessStatus: return accessStatus()
        case .spacesIsolate: return try await isolate(params)
        case .sessionsCreate: return try await isolate(params, session: true)
        case .spacesDestroyIsolation: return try await destroyIsolation(params)
        case .tabsUpload: return try await upload(params)
        }
    }

    // MARK: Connection and discovery

    private func hello(_ params: CLIControlParams) throws -> CLIControlJSONValue {
        let version = try params.int("protocol") ?? Int64(CLIControlProtocolVersion)
        guard version == Int64(CLIControlProtocolVersion) else {
            throw CLIControlErrorBody(.unsupportedProtocol,
                "Circa speaks protocol \(CLIControlProtocolVersion); the client asked for \(version).")
        }
        return [
            "app": "Circa", "version": .string(appVersion), "protocol": .int(Int64(CLIControlProtocolVersion)),
            "minClientProtocol": 1, "pid": .int(Int64(getpid())), "bundleID": .string(bundleID),
        ]
    }

    private func methods(_ params: CLIControlParams) throws -> CLIControlJSONValue {
        let name = try params.string("name")
        let catalog = Self.catalog.filter { name == nil || $0.name == name }
        if let name, catalog.isEmpty { throw CLIControlErrorBody(.methodNotFound, "Unknown method \(name)") }
        let encoded = try catalog.map { descriptor -> CLIControlJSONValue in
            let data = try JSONEncoder().encode(descriptor)
            return try JSONDecoder().decode(CLIControlJSONValue.self, from: data)
        }
        return ["methods": .array(encoded)]
    }

    private func status() async throws -> CLIControlJSONValue {
        let inventory = try await makeInventory()
        let front = inventory.frontmost
        let activeSpace = front.flatMap { window in inventory.spaces.first { $0.id == window.activeSpaceID } }
        let activeTab = front.flatMap { inventory.activeTab(in: $0) }
        return [
            "app": "Circa", "version": .string(appVersion), "protocol": .int(Int64(CLIControlProtocolVersion)),
            "pid": .int(Int64(getpid())), "bundleID": .string(bundleID), "socket": .string(socketPath()),
            "windowCount": .int(Int64(inventory.windows.count)), "spaceCount": .int(Int64(inventory.spaces.count)),
            "tabCount": .int(Int64(inventory.tabs.count)),
            "activeWindowID": front.map { .string($0.id.rawValue.uuidString) } ?? .null,
            "activeSpaceID": activeSpace.map { .string($0.id.rawValue.uuidString) } ?? .null,
            "activeSpaceName": activeSpace.map { .string($0.name) } ?? .null,
            "activeTabID": activeTab.map { .string($0.tabID.rawValue.uuidString) } ?? .null,
        ]
    }

    // MARK: Inventory

    private func listSpaces() async throws -> CLIControlJSONValue {
        let inventory = try await makeInventory()
        let activeSpaceID = inventory.frontmost?.activeSpaceID
        return ["spaces": .array(inventory.spaces.map { space in
            [
                "id": .string(space.id.rawValue.uuidString), "name": .string(space.name),
                "profileID": .string(space.profileID.rawValue.uuidString),
                "isolated": .bool(isolationRecord(space.id)?.profileID == space.profileID),
                "profileName": .string(inventory.profiles.first { $0.id == space.profileID }?.name ?? ""),
                "active": .bool(space.id == activeSpaceID),
                "tabCount": .int(Int64(inventory.tabs.filter { $0.spaceID == space.id }.count)),
            ]
        })]
    }

    private func activateSpace(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let inventory = try await makeInventory()
        let window = try inventory.window(try params.string("window"))
        let space = try inventory.space(try params.required("space"))
        guard window.isStandalone == false else {
            throw CLIControlErrorBody(.invalidParams, "This window shows a single Space.")
        }
        await window.session.showForControl(spaceID: space.id)
        await window.session.waitForPendingCommands()
        try Task.checkCancellation()
        guard window.session.snapshot?.activeSpaceID == space.id else {
            throw CLIControlErrorBody(.internalError, "The Space could not be activated.")
        }
        return ["windowID": .string(window.id.rawValue.uuidString), "spaceID": .string(space.id.rawValue.uuidString),
                "spaceName": .string(space.name)]
    }

    private func listWindows() async throws -> CLIControlJSONValue {
        let inventory = try await makeInventory()
        return ["windows": .array(inventory.windows.map { window in
            let space = inventory.spaces.first { $0.id == window.activeSpaceID }
            // The window title follows its active page.
            let restricted = inventory.activeTab(in: window).map(Self.isRestricted) ?? false
            var fields: [String: CLIControlJSONValue] = [
                "id": .string(window.id.rawValue.uuidString), "active": .bool(window.id == inventory.frontmost?.id),
                "title": .string(restricted ? "" : window.controller.window?.title ?? ""),
                "activeSpaceID": .string(window.activeSpaceID.rawValue.uuidString),
                "activeSpaceName": .string(space?.name ?? ""),
                "tabCount": .int(Int64(inventory.tabs.filter { $0.window.id == window.id }.count)),
            ]
            if restricted { fields["restricted"] = true }
            return .object(fields)
        })]
    }

    private func listTabs(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let inventory = try await makeInventory()
        var tabs = inventory.tabs.filter { limit?.admits($0) ?? true }
        if limit != nil && (params.values["space"] != nil || params.values["window"] != nil) { throw CLIControlLimit.denied }
        if let spaceRef = try params.string("space") {
            let space = try inventory.space(spaceRef)
            tabs = tabs.filter { $0.spaceID == space.id }
        }
        if let windowRef = try params.string("window") {
            let window = try inventory.window(windowRef)
            tabs = tabs.filter { $0.window.id == window.id }
        }
        if let session = try sessionName(params) {
            tabs = tabs.filter { sessions.owner(of: $0.tabID.rawValue) == session }
        }
        let search = try params.string("search")
        if search?.isEmpty == true { throw CLIControlErrorBody(.invalidParams, "search must not be empty") }
        // Match only the fields we would return, after applying scope and restricted-page masking.
        let rows = tabs.map { describe($0, inventory: inventory) }
        guard let search else { return ["tabs": .array(rows)] }
        return ["tabs": .array(rows.filter { row in
            ["title", "url"].contains { row[$0]?.stringValue?.localizedCaseInsensitiveContains(search) == true }
        })]
    }

    private func describe(_ tab: CLIControlTabEntry, inventory: CLIControlInventory) -> CLIControlJSONValue {
        let surface = tab.window.session.surface(for: tab.occurrenceID)
        let state = surface?.navigationState
        // A restricted tab stays listed, so it can be closed or shown, but says nothing of its page.
        let restricted = Self.isRestricted(tab)
        let title = restricted ? "" : tab.record?.customTitle ?? state?.title ?? tab.record?.pageTitle ?? ""
        let url = restricted ? "" : (surface?.currentURL ?? state?.committedURL ?? tab.record?.url ?? tab.url).absoluteString
        var fields: [String: CLIControlJSONValue] = [
            "id": .string(tab.tabID.rawValue.uuidString), "occurrenceID": .string(tab.occurrenceID.rawValue.uuidString),
            "windowID": .string(tab.window.id.rawValue.uuidString), "spaceID": .string(tab.spaceID.rawValue.uuidString),
            "spaceName": .string(inventory.spaces.first { $0.id == tab.spaceID }?.name ?? ""),
            "profileID": .string(tab.profileID?.rawValue.uuidString ?? ""),
            "title": .string(title), "url": .string(url),
            "active": .bool(inventory.isActive(tab)), "loading": .bool(state?.isLoading ?? false),
            "pinned": .bool(tab.record?.pinnedURL != nil), "live": .bool(surface != nil),
        ]
        if restricted { fields["restricted"] = true }
        if let owner = sessions.owner(of: tab.tabID.rawValue) { fields["session"] = .string(owner) }
        return .object(fields)
    }

    /// Whether the tab shows, or is about to show, a document control may not touch. A live surface
    /// decides once it has a document; until then the stored address does.
    static func isRestricted(_ tab: CLIControlTabEntry) -> Bool {
        isRestricted(access: tab.window.session.surface(for: tab.occurrenceID)?.cliAccess,
                     stored: [tab.url, tab.record?.url])
    }

    static func isRestricted(access: BrowserCLIControlPolicy.Access?, stored: [URL?]) -> Bool {
        switch access {
        case .allowed: false
        case .restricted: true
        case .notReady, nil: !stored.allSatisfy { $0.map(BrowserCLIControlPolicy.allows) ?? true }
        }
    }

    // MARK: Tabs and navigation

    private func openTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let url = try Self.validateNavigationURL(try params.required("url"))
        let session = try sessionName(params)
        let inventory = try await makeInventory()
        if session != nil, changingIsolation { throw CLIControlErrorBody(.invalidRequest, "Wait for the Space change to finish.") }
        let window = try inventory.window(try params.string("window"))
        let space: CLIControlInventory.Space
        if let session { try sessions.requireAvailable(session) }
        if let session, let pair = temporarySessions[session] ?? sessions.persistent[session] {
            guard let target = inventory.spaces.first(where: { $0.id == pair.spaceID && $0.profileID == pair.profileID }),
                  try params.string("space").map({ try inventory.space($0).id == pair.spaceID }) ?? true else {
                throw CLIControlErrorBody(.invalidParams, "This isolated session requires its own Space.")
            }
            space = target
        } else if let spaceRef = try params.string("space") { space = try inventory.space(spaceRef) }
        else if let active = inventory.spaces.first(where: { $0.id == window.activeSpaceID }) { space = active }
        else { throw CLIControlErrorBody(.notFound, "The window has no active Space.") }
        if let scope = limit?.space, scope != space.id.rawValue { throw CLIControlLimit.denied }
        if window.isStandalone, space.id != window.activeSpaceID {
            throw CLIControlErrorBody(.invalidParams, "This window shows a single Space; pick another window.")
        }
        let activate = try params.bool("activate") ?? false
        let viewport = try params.string("viewport").flatMap(CLIControlViewport.init)
        // Set the native host before Chromium receives its first navigation. Responsive
        // layouts and startup scripts must both see the requested size.
        let opening = window.session.openTabForControl(url: url, spaceID: space.id, activate: activate) { surface in
            if let viewport, surface.hostView.window == nil {
                surface.hostView.setFrameSize(CGSize(width: viewport.width, height: viewport.height))
            }
        }
        guard let tab = await opening.controlValue else {
            try Task.checkCancellation()
            throw CLIControlErrorBody(.internalError, "The tab could not be opened.")
        }
        if let session { try sessions.claim(tabID: tab.id.rawValue, session: session, force: true) }
        await window.session.waitForPendingCommands()
        try Task.checkCancellation()
        let surface = window.session.surface(for: tab.occurrenceID)
        if try params.bool("wait") ?? true, let surface {
            try await waitForNavigation(surface, to: url, timeoutMs: try timeout(params))
        }
        let state = surface?.navigationState
        let restricted = surface?.cliAccess == .restricted
        return [
            "id": .string(tab.id.rawValue.uuidString), "occurrenceID": .string(tab.occurrenceID.rawValue.uuidString),
            "windowID": .string(window.id.rawValue.uuidString), "spaceID": .string(space.id.rawValue.uuidString),
            "spaceName": .string(space.name),
            "url": .string(restricted ? "" : (surface?.currentURL ?? url).absoluteString),
            "title": .string(restricted ? "" : state?.title ?? ""),
            "loading": .bool(state?.isLoading ?? false), "active": .bool(activate),
            "session": session.map { .string($0) } ?? .null,
        ]
    }

    private func activateTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, _) = try await resolveTab(params)
        let session = tab.window.session
        await session.showForControl(spaceID: tab.spaceID, tabID: tab.tabID)
        await session.waitForPendingCommands()
        try Task.checkCancellation()
        guard session.organization?.selectedTab?.id == tab.tabID else {
            throw CLIControlErrorBody(.internalError, "The tab could not be selected.")
        }
        tab.window.controller.window?.orderFront(nil)
        return ["id": .string(tab.tabID.rawValue.uuidString), "windowID": .string(tab.window.id.rawValue.uuidString),
                "spaceID": .string(tab.spaceID.rawValue.uuidString), "active": true]
    }

    /// With a session, only a tab that session claimed is closed, unless `force` is set.
    private func closeTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, _) = try await resolveTab(params)
        if let session = try sessionName(params), try params.bool("force") != true {
            let owner = sessions.owner(of: tab.tabID.rawValue)
            guard owner == session else {
                if let owner { throw CLIControlSessionRegistry.claimedError(tabID: tab.tabID.rawValue, owner: owner) }
                throw CLIControlErrorBody(code: CLIControlSessionRegistry.tabClaimedCode,
                    message: "Tab \(tab.tabID.rawValue.uuidString) is not claimed by session \(session); pass force to close it anyway.")
            }
        }
        let closed = try await close(tab)
        if closed { try sessions.release(tabID: tab.tabID.rawValue, session: nil) }
        return ["id": .string(tab.tabID.rawValue.uuidString), "closed": .bool(closed)]
    }

    /// Closes one tab occurrence; true when it is gone afterwards.
    private func close(_ tab: CLIControlTabEntry) async throws -> Bool {
        try Task.checkCancellation()
        let session = tab.window.session
        _ = await session.closeTabForControl(tabID: tab.tabID, occurrenceID: tab.occurrenceID, spaceID: tab.spaceID).controlValue
        await session.waitForPendingCommands()
        try Task.checkCancellation()
        guard let after = try? await makeInventory() else { return false }
        return !after.tabs.contains { $0.occurrenceID == tab.occurrenceID }
    }

    // MARK: Sessions

    private func sessionName(_ params: CLIControlParams) throws -> String? {
        try params.string("session").map(CLIControlSessionRegistry.validate)
    }

    /// Refuses a caller that names its session from acting on a tab another session claimed.
    private func checkClaim(_ tab: CLIControlTabEntry, _ params: CLIControlParams) throws {
        guard let session = try sessionName(params) else { return }
        try sessions.requireAvailable(session)
        guard let owner = sessions.owner(of: tab.tabID.rawValue), owner != session else { return }
        throw CLIControlSessionRegistry.claimedError(tabID: tab.tabID.rawValue, owner: owner)
    }

    private func claimTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let session = try CLIControlSessionRegistry.validate(try params.required("session"))
        let (tab, _) = try await resolveTab(params)
        guard !changingIsolation else { throw CLIControlErrorBody(.invalidRequest, "Wait for the Space change to finish.") }
        if let pair = temporarySessions[session] ?? sessions.persistent[session],
           pair.spaceID != tab.spaceID || pair.profileID != tab.profileID || tab.window.isStandalone {
            throw CLIControlErrorBody(.invalidParams, "Isolated sessions can only claim tabs in their own Space.")
        }
        let previous = sessions.owner(of: tab.tabID.rawValue)
        try sessions.claim(tabID: tab.tabID.rawValue, session: session, force: try params.bool("force") ?? false)
        return ["id": .string(tab.tabID.rawValue.uuidString), "session": .string(session),
                "previousSession": previous.map { .string($0) } ?? .null]
    }

    private func releaseTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let session = try sessionName(params)
        let (tab, _) = try await resolveTab(params)
        let previous = sessions.owner(of: tab.tabID.rawValue)
        guard try sessions.release(tabID: tab.tabID.rawValue, session: session) else {
            throw CLIControlSessionRegistry.claimedError(tabID: tab.tabID.rawValue, owner: previous ?? "")
        }
        return ["id": .string(tab.tabID.rawValue.uuidString), "released": .bool(previous != nil),
                "previousSession": previous.map { .string($0) } ?? .null]
    }

    private func listSessions() async throws -> CLIControlJSONValue {
        _ = try await makeInventory()
        let names = Set(sessions.listSessions().map(\.name)).union(temporarySessions.keys).union(sessions.persistent.keys)
        return ["sessions": .array(names.sorted().map { name in
            let ids = sessions.claimedTabs(for: name)
            var row: [String: CLIControlJSONValue] = ["name": .string(name), "tabCount": .int(Int64(ids.count)),
                "tabIDs": .array(ids.map { .string($0.uuidString) })]
            if let pair = temporarySessions[name] ?? sessions.persistent[name] {
                row["temporary"] = .bool(temporarySessions[name] != nil)
                row["persistent"] = .bool(sessions.persistent[name] != nil)
                row["available"] = .bool(!sessions.unavailable.contains(name))
                row["spaceID"] = .string(pair.spaceID.rawValue.uuidString)
                row["profileID"] = .string(pair.profileID.rawValue.uuidString)
            }
            return .object(row)
        })]
    }

    /// Closes every tab the session claimed, and nothing else, then forgets the session. Stopping
    /// control in between leaves the remaining tabs open and claimed.
    private func closeSession(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let session = try CLIControlSessionRegistry.validate(try params.required("session"))
        let inventory = try await makeInventory()
        let temporary = temporarySessions[session]
        let isolated = temporary ?? sessions.persistent[session]
        if let isolated {
            guard !changingIsolation, inventory.tabs.allSatisfy({ entry in
                sessions.owner(of: entry.tabID.rawValue) != session ||
                    (entry.spaceID == isolated.spaceID && entry.profileID == isolated.profileID && !entry.window.isStandalone)
            }) else { throw CLIControlErrorBody(.invalidRequest, "Release tabs outside this isolated Space first.") }
            changingIsolation = true
        }
        defer { if isolated != nil { changingIsolation = false } }
        var closedTabIDs: [UUID] = []
        for tabID in sessions.claimedTabs(for: session) {
            // Re-check ownership: a claim may have moved while earlier tabs closed.
            guard sessions.owner(of: tabID) == session else { continue }
            var gone = true
            for entry in inventory.tabs where entry.tabID.rawValue == tabID {
                if !(try await close(entry)) { gone = false }
            }
            if gone {
                closedTabIDs.append(tabID)
                try sessions.release(tabID: tabID, session: session)
            }
        }
        try Task.checkCancellation()
        var result: [String: CLIControlJSONValue] = ["session": .string(session),
            "closedTabIDs": .array(closedTabIDs.map { .string($0.uuidString) }), "closedCount": .int(Int64(closedTabIDs.count))]
        if let temporary {
            try await removeIsolation(temporary)
            temporarySessions[session] = nil
            result["destroyed"] = true
        }
        guard sessions.claimedTabs(for: session).isEmpty else {
            throw CLIControlErrorBody(.invalidRequest, "Some session tabs are still open. Retry closing the session.")
        }
        try sessions.removeSession(session)
        return .object(result)
    }

    private func navigateTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let url = try Self.validateNavigationURL(try params.required("url"))
        let (tab, surface, _) = try await liveSurface(params, enforceClaim: true)
        surface.navigate(to: url)
        tab.window.session.updateDestination(for: surface, to: url)
        if try params.bool("wait") ?? true {
            try await waitForNavigation(surface, to: url, timeoutMs: try timeout(params))
        }
        return Self.pageSummary(tab, surface)
    }

    /// The destination of a history step is judged before the step: a tab never moves to a page
    /// control may not touch.
    private func history(_ method: String, _ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface, _) = try await liveSurface(params, enforceClaim: true)
        let session = tab.window.session
        switch method {
        case "tabs.back":
            guard surface.navigationState.canGoBack, let destination = surface.cliHistoryDestination(forward: false) else {
                throw CLIControlErrorBody(.notFound, "The tab has no previous page.")
            }
            guard BrowserCLIControlPolicy.allows(destination) else { throw BrowserCLIControlError.restrictedPage }
            if let url = surface.goBack() { session.updateDestination(for: surface, to: url) }
        case "tabs.forward":
            guard surface.navigationState.canGoForward, let destination = surface.cliHistoryDestination(forward: true) else {
                throw CLIControlErrorBody(.notFound, "The tab has no next page.")
            }
            guard BrowserCLIControlPolicy.allows(destination) else { throw BrowserCLIControlError.restrictedPage }
            if let url = surface.goForward() { session.updateDestination(for: surface, to: url) }
        default:
            surface.reload()
        }
        if try params.bool("wait") ?? false {
            try await Task.sleep(for: .milliseconds(100))
            try await waitForLoad(surface, timeoutMs: try timeout(params))
        }
        return Self.pageSummary(tab, surface)
    }

    private func waitTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let selector = try params.string("selector")
        let text = try params.string("text")
        let requestedState = try params.string("state")
        guard let state = CLIControlSelectorState(rawValue: requestedState ?? "attached"),
              requestedState == nil || selector != nil, selector?.isEmpty != true, text?.isEmpty != true else {
            throw CLIControlErrorBody(.invalidParams, "Use a non-empty selector with a valid state and omit empty text.")
        }
        let (tab, surface, created) = try await liveSurface(params)
        let ms = try params.int("ms")
        let load = try params.bool("load") ?? (selector == nil && text == nil && ms == nil)
        if let ms {
            guard (0...Int64(Self.maximumTimeoutMs)).contains(ms) else {
                throw CLIControlErrorBody(.invalidParams, "ms must be between 0 and \(Self.maximumTimeoutMs)")
            }
            try await Task.sleep(for: .milliseconds(ms))
        }
        let idle = try params.bool("networkIdle") == true
        if load || idle || selector != nil || text != nil {
            let timeoutMs = try timeout(params)
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMs))
            try await awaitDocument(surface, storedURL: tab.url, created: created, deadline: deadline, timeoutMs: timeoutMs)
            let observation = UUID()
            let activity = CLIControlNetworkIdle()
            defer { if idle { surface.cliStopObserving(id: observation) } }
            if idle {
                let attached = try await surface.cliObserve(id: observation, network: true, console: false, detailed: false) {
                    activity.receive($0)
                }
                guard attached else { throw CLIControlErrorBody(.invalidParams, "Network idle requires a live Chromium tab.") }
            }
            let script = CLIControlPageScripts.waitCheckScript(selector: selector, text: text, state: state)
            while true {
                try Self.check(surface)
                let settled = !surface.navigationState.isLoading && !Self.showsPlaceholder(surface)
                if activity.incomplete { throw CLIControlErrorBody(.internalError, "Incomplete network observation.") }
                if (!load && !idle || settled), (!idle || activity.quiet()),
                   let check = try await scriptIfReady(surface, script) {
                    let ready = !load || check["ready"]?.boolValue == true
                    if ready, !idle || activity.quiet(), selector == nil || check["selector"]?.boolValue == true, text == nil || check["text"]?.boolValue == true {
                        break
                    }
                }
                guard ContinuousClock.now < deadline else {
                    throw CLIControlErrorBody(.timeout, "The condition did not hold within \(timeoutMs) ms.")
                }
                try await Task.sleep(for: .milliseconds(150))
            }
        }
        var result = Self.pageSummary(tab, surface).objectValue ?? [:]
        result["satisfied"] = true
        return .object(result)
    }

    /// A page script's value, or nil when the page could not run it yet (it may be between two
    /// documents). A restricted page and a cancelled request still end the wait.
    private func scriptIfReady(_ surface: ControlSurface, _ script: String) async throws -> CLIControlJSONValue? {
        do { return try await runScript(surface, script) }
        catch let error as CLIControlErrorBody where error.knownCode == .invalidParams { throw error }
        catch let error as BrowserCLIControlError where error == .restrictedPage { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { return nil }
    }

    // MARK: Reading pages

    private func readTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params)
        let maxChars = Int(try params.int("maxChars") ?? Int64(Self.defaultReadChars))
        guard (1...Self.maximumReadChars).contains(maxChars) else {
            throw CLIControlErrorBody(.invalidParams, "maxChars must be between 1 and \(Self.maximumReadChars)")
        }
        // One extra character tells whether the text was cut.
        let page = try await surface.cliReadPageText(maxChars: maxChars + 1)
        let truncated = page.text.count > maxChars
        return [
            "id": .string(tab.tabID.rawValue.uuidString), "title": .string(page.title), "url": .string(page.url),
            "text": .string(String(page.text.prefix(maxChars))), "truncated": .bool(truncated),
        ]
    }

    private func snapshotTab(_ params: CLIControlParams, find: Bool = false) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params)
        return try await outline(params, tab: tab, surface: surface, find: find)
    }

    private func outline(_ params: CLIControlParams, tab: CLIControlTabEntry, surface: ControlSurface,
                         find: Bool) async throws -> CLIControlJSONValue {
        let maxElements = Int(try params.int("maxElements") ?? 500)
        guard (1...5_000).contains(maxElements) else { throw CLIControlErrorBody(.invalidParams, "maxElements must be between 1 and 5000") }
        let firstElementID = nextElementID
        nextElementID += maxElements
        if find, let native = try await surface.cliFindAccessible(role: params.required("role"), name: params.string("name"),
            limit: maxElements, firstID: firstElementID, register: CLIControlPageScripts.registerAccessibleNode) {
            if try params.bool("strict") == true, native.matches.count != 1 || native.truncated {
                throw CLIControlErrorBody(native.matches.isEmpty && !native.truncated ? .notFound : .invalidParams,
                                          "Expected exactly one matching element.")
            }
            let elements = native.matches.map { match -> CLIControlJSONValue in
                var item: [String: CLIControlJSONValue] = ["role": .string(match.role), "name": .string(match.name), "ref": .string(match.ref)]
                if let frame = match.frame { item["frame"] = .string(frame) }
                return .object(item)
            }
            let text = native.matches.map { "[\($0.ref)] \($0.role) " + CLIControlPageScripts.literal($0.name) }.joined(separator: "\n")
            return ["id": .string(tab.tabID.rawValue.uuidString), "source": "accessibility",
                    "title": .string(surface.navigationState.title ?? ""), "url": .string(surface.currentURL?.absoluteString ?? ""),
                    "generation": native.generation.map { .string($0) } ?? .null,
                    "elements": .array(elements), "text": .string(text), "truncated": .bool(native.truncated)]
        }
        let script = CLIControlPageScripts.snapshotScript(interactive: try params.bool("interactive") ?? false,
            selector: try params.string("selector"), maxElements: maxElements, firstElementID: firstElementID,
            role: try params.string("role"), name: try params.string("name"))
        let value = try await runScript(surface, script)
        if find, try params.bool("strict") == true {
            let count = value["elements"]?.arrayValue?.count ?? 0
            guard count == 1, value["truncated"] == false else {
                throw CLIControlErrorBody(count == 0 ? .notFound : .invalidParams, "Expected exactly one matching element.")
            }
        }
        let snapshot: CLIControlJSONValue = [
            "id": .string(tab.tabID.rawValue.uuidString), "url": value["url"] ?? "", "title": value["title"] ?? "",
            "generation": value["generation"] ?? .null, "text": value["text"] ?? "",
            "elements": value["elements"] ?? [], "truncated": value["truncated"] ?? false,
        ]
        guard try params.bool("diff") == true else { return snapshot }
        let key = CLIControlDiffCache.Key(tab: tab.occurrenceID.rawValue, session: try sessionName(params),
            selector: try params.string("selector"), interactive: try params.bool("interactive") ?? false, maximum: maxElements)
        return diffs.compare(snapshot, key: key)
    }

    private func viewportTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params, enforceClaim: true)
        guard let size = CLIControlViewport(try params.required("viewport")) else {
            throw CLIControlErrorBody(.invalidParams, "Use WIDTHxHEIGHT.")
        }
        guard tab.window.session.surface(for: tab.occurrenceID) === surface,
              tab.window.session.selectedSurface !== surface, surface.hostView.window == nil else {
            throw CLIControlErrorBody(.invalidRequest, "Resize a detached background tab, not a visible tab.")
        }
        // No emulation override persists when the user shows the tab. The window
        // takes over the same host's geometry as part of normal placement.
        surface.hostView.setFrameSize(CGSize(width: size.width, height: size.height))
        try Self.check(surface)
        return ["id": .string(tab.tabID.rawValue.uuidString), "width": .int(Int64(size.width)), "height": .int(Int64(size.height))]
    }

    private func screenshotTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params)
        if let index = try params.int("tileIndex") {
            let tile = try await surface.cliCapturePNGTile(index: Int(index), source: try params.string("tileSource"))
            try Self.check(surface)
            let region = tile.region
            return [
                "id": .string(tab.tabID.rawValue.uuidString), "mimeType": "image/png",
                "width": .int(Int64(region.width)), "height": .int(Int64(region.height)),
                "x": .int(Int64(region.x)), "y": .int(Int64(region.y)),
                "pageWidth": .int(Int64(region.pageWidth)), "pageHeight": .int(Int64(region.pageHeight)),
                "tileIndex": .int(index), "tileCount": .int(Int64(region.count)), "tileSource": .string(tile.source),
                "byteCount": .int(Int64(tile.png.count)), "dataBase64": .string(tile.png.base64EncodedString()),
            ]
        }
        let width = try params.int("width").map { Int($0) }
        let data = try await surface.cliCapturePNGScreenshot(fullPage: try params.bool("fullPage") ?? false, width: width)
        try Self.check(surface)
        let state = surface.navigationState
        guard data.count >= 24 else { throw BrowserCLIControlError.screenshotFailed("Invalid PNG.") }
        let pixels = data[16..<20].reduce(Int64(0)) { $0 * 256 + Int64($1) }
        let height = data[20..<24].reduce(Int64(0)) { $0 * 256 + Int64($1) }
        let reduced = try params.bool("fullPage") == true && Double(pixels) < surface.documentView.bounds.width * 0.75
        return [
            "id": .string(tab.tabID.rawValue.uuidString), "url": .string(surface.currentURL?.absoluteString ?? ""),
            "width": .int(pixels), "height": .int(height), "reduced": .bool(reduced),
            "title": .string(state.title ?? ""), "mimeType": "image/png", "byteCount": .int(Int64(data.count)),
            "dataBase64": .string(data.base64EncodedString()),
        ]
    }

    /// Never ask a blocked renderer for the state of its own dialog. Only the four
    /// JavaScript kinds are controllable. Native permissions, credentials and file
    /// confirmations must remain under the user's control.
    static func javaScriptDialog(_ key: ObjectIdentifier) -> BrowserPageDialogSpec? {
        guard let spec = BrowserPageDialogCenter.shared.presentedDialog(for: key),
              [.alert, .confirm, .prompt, .beforeUnload].contains(spec.kind) else { return nil }
        return spec
    }

    private func dialogTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, _) = try await resolveTab(params)
        try checkClaim(tab, params)
        guard !Self.isRestricted(tab) else { throw BrowserCLIControlError.restrictedPage }
        let action = try params.required("action")
        let text = try params.string("text")
        let id = CLIControlJSONValue.string(tab.tabID.rawValue.uuidString)
        guard let surface = tab.window.session.surface(for: tab.occurrenceID),
              let spec = Self.javaScriptDialog(ObjectIdentifier(surface)) else {
            if action == "status", text == nil { return ["id": id, "open": false] }
            throw CLIControlErrorBody(.notFound, "No JavaScript dialog is open.")
        }
        try surface.cliRequireControllableDocument()
        let kind = CLIControlJSONValue.string(spec.kind.rawValue)
        if text != nil && (spec.kind != .prompt || action != "accept") {
            throw CLIControlErrorBody(.invalidParams, "Only a prompt accepts text.")
        }
        if action == "status" {
            return ["id": id, "open": true, "kind": kind, "message": .string(String((spec.message ?? "").prefix(4096)))]
        }
        let accept = action == "accept"
        guard BrowserPageDialogCenter.shared.respond(for: ObjectIdentifier(surface), accept: accept, fieldValues: text.map { [$0] }) else {
            throw CLIControlErrorBody(.notFound, "The dialog closed.")
        }
        return ["id": id, "open": false, "kind": kind, "accepted": .bool(accept)]
    }

    private func evalTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params, enforceClaim: true)
        let expression: String = try params.required("expression")
        let result = try await BrowserCLIControlPolicy.$evaluationTimeoutMs.withValue(try timeout(params)) {
            try await surface.cliEvaluateJavaScript(expression, awaitPromise: try params.bool("awaitPromise") ?? true)
        }
        if let exception = result.exceptionMessage {
            throw CLIControlErrorBody(.pageException, exception)
        }
        try Self.check(surface)
        return ["id": .string(tab.tabID.rawValue.uuidString), "url": .string(surface.currentURL?.absoluteString ?? ""),
                "value": Self.decodeJSON(result.valueJSON)]
    }

    // MARK: Acting on pages

    private func clickTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params, enforceClaim: true)
        let x: Double, y: Double
        if let px = try params.double("x"), let py = try params.double("y") {
            let viewport = try await runScript(surface, "({width: innerWidth, height: innerHeight})")
            guard px >= 0, py >= 0, px < (viewport["width"]?.doubleValue ?? 0), py < (viewport["height"]?.doubleValue ?? 0) else {
                throw CLIControlErrorBody(.invalidParams, "Click coordinates must be inside the viewport.")
            }
            (x, y) = (px, py)
            try await surface.cliPositionPointer(x: x, y: y)
            try checkClaim(tab, params)
        }
        else {
            let ready = try await readyTarget(tab, surface, params, action: .tabsClick)
            (x, y) = (ready.x, ready.y)
        }
        do {
            try await surface.cliDispatchClick(x: x, y: y)
        } catch BrowserCLIControlError.closedAfterClick {
            // Confirm removal against the model below. A surface can also be replaced.
        }
        try await Task.sleep(for: .milliseconds(150))
        if surface.isDisposed {
            let inventory = try await makeInventory()
            guard !inventory.tabs.contains(where: { $0.tabID == tab.tabID || $0.occurrenceID == tab.occurrenceID }) else {
                throw CLIControlErrorBody(.notFound, "The surface changed after clicking. Check the tab before retrying.")
            }
            return ["id": .string(tab.tabID.rawValue.uuidString), "clicked": true, "closed": true,
                    "x": .number(x), "y": .number(y)]
        }
        try Self.check(surface)
        var result = Self.pageSummary(tab, surface).objectValue ?? [:]
        result["clicked"] = true
        result["x"] = .number(x)
        result["y"] = .number(y)
        return .object(result)
    }

    private func hoverTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params, enforceClaim: true)
        let target = try await readyTarget(tab, surface, params, action: .tabsHover)
        try await surface.cliPositionPointer(x: target.x, y: target.y)
        try Self.check(surface)
        var result = Self.pageSummary(tab, surface).objectValue ?? [:]
        result["hovered"] = true
        result["x"] = .number(target.x)
        result["y"] = .number(target.y)
        return .object(result)
    }

    private func dragTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params, enforceClaim: true)
        let generation = surface.documentGeneration
        let destination = try params.required("destination")
        var values = params.values
        values["ref"] = nil
        values["selector"] = nil
        values[destination.hasPrefix("@") ? "ref" : "selector"] = .string(destination)
        // Prepare the destination first so the pointer starts over the source.
        let end = try await readyTarget(tab, surface, CLIControlParams(values), action: .tabsDrag)
        let start = try await readyTarget(tab, surface, params, action: .tabsClick)
        guard generation == surface.documentGeneration, start.generation == end.generation else {
            throw CLIControlErrorBody(.staleRef, "The document changed before the drag.")
        }
        let status = try await runScript(surface, CLIControlPageScripts.dragScript(
            source: start.ref, destination: end.ref, generation: start.generation))
        try Self.check(surface)
        if status["mode"] == "pointer" {
            try checkClaim(tab, params)
            guard generation == surface.documentGeneration, tab.window.session.surface(for: tab.occurrenceID) === surface,
                  limit?.admits(tab) ?? true, status["x"]?.doubleValue == start.x, status["y"]?.doubleValue == start.y,
                  status["toX"]?.doubleValue == end.x, status["toY"]?.doubleValue == end.y else {
                throw CLIControlErrorBody(.staleRef, "The targets changed. Keep both drag targets visible and unobstructed.")
            }
            try await surface.cliDispatchDrag(x: start.x, y: start.y, toX: end.x, toY: end.y)
        } else if status["mode"] != "html" || status["dragged"] != true {
            throw CLIControlErrorBody(.invalidRequest, "The page rejected the drag or drop.")
        }
        try Self.check(surface)
        var result = Self.pageSummary(tab, surface).objectValue ?? [:]
        result["dragged"] = true
        result["mode"] = status["mode"]
        return .object(result)
    }

    private func frameTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let origin = try CLIControlLimit.parseOrigin(params.required("origin"))
        let name = try params.string("name")
        guard name?.utf8.contains(0) != true, (name?.utf8.count ?? 0) <= 512 else {
            throw CLIControlErrorBody(.invalidParams, "Invalid frame name.")
        }
        let (tab, surface) = try await resolveTabSurface(params, enforceClaim: true)
        guard limit == nil else { throw CLIControlLimit.denied }
        let action = try params.required("action")
        let ref = try params.string("ref")
        let first = nextElementID
        nextElementID += 500
        let script = try CLIControlPageScripts.frameScript(origin: origin, action: action, ref: ref,
            selector: params.string("selector"), generation: params.string("generation"), value: params.string("value"),
            interactive: params.bool("interactive") == true, firstID: first)
        try checkClaim(tab, params)
        let reply = try await surface.cliFrameOperation(origin: origin, name: name, script: script)
        try Self.check(surface)
        guard limit == nil else { throw CLIControlLimit.denied }
        let data = Self.decodeJSON(reply.valueJSON)
        if let code = data["error"]?.stringValue {
            throw Self.scriptError(code: code, message: data["message"]?.stringValue ?? "", ref: ref)
        }
        var result: [String: CLIControlJSONValue] = ["id": .string(tab.tabID.rawValue.uuidString)]
        if action == "snapshot", data["elements"]?.arrayValue != nil, data["text"]?.stringValue != nil {
            for field in ["title", "url", "generation", "text", "elements", "truncated"] { result[field] = data[field] }
        } else if action == "click", data["clicked"] == true { result["clicked"] = true }
        else if action == "fill", data["filled"] == true { result["filled"] = true }
        else { throw CLIControlErrorBody(.invalidRequest, "The frame did not confirm the requested operation.") }
        return .object(result)
    }

    private func upload(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let origin = try CLIControlLimit.parseOrigin(params.required("origin"))
        let additional = params.values["additional"]?.arrayValue ?? []
        let parts = [params] + additional.map { CLIControlParams($0.objectValue ?? [:]) }
        var files: [(name: String, data: String)] = []
        var total = 0
        for part in parts {
            let name = try part.required("filename")
            let bytes = try part.required("dataBase64")
            guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 255,
                  !name.contains("/"), !name.contains("\\"), name.rangeOfCharacter(from: .controlCharacters) == nil,
                  let data = Data(base64Encoded: bytes), total + data.count <= 524288 else {
                throw CLIControlErrorBody(.invalidParams, "Supply base names and at most 512 KiB of file data in total.")
            }
            total += data.count
            files.append((name, bytes))
        }
        let (tab, surface) = try await resolveTabSurface(params, enforceClaim: true)
        guard let url = surface.navigationState.committedURL, CLIControlLimit.webOrigin(url) == origin else {
            throw CLIControlErrorBody(.invalidParams, "The page origin changed.")
        }
        try checkClaim(tab, params)
        let result = try await runScript(surface, CLIControlPageScripts.attachFiles(
            ref: params.string("ref"), selector: params.string("selector"), generation: params.string("generation"),
            origin: origin, files: files), ref: params.string("ref"))
        guard result["attached"] == true else { throw CLIControlErrorBody(.invalidRequest, "Attachment failed.") }
        return ["id": .string(tab.tabID.rawValue.uuidString), "byteCount": .int(Int64(total)),
                "fileCount": .int(Int64(files.count)), "attached": true]
    }

    private func fillTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params, enforceClaim: true)
        let target = try await readyTarget(tab, surface, params, action: .tabsFill)
        let ref = target.ref
        let value: String = try params.required("value")
        let prepared = try await runScript(surface, CLIControlPageScripts.prepareFillScript(
            ref: ref, selector: nil, value: value, useNativeSetter: false, expectedGeneration: target.generation), ref: ref)
        var filled = prepared["filled"]?.boolValue == true
        if prepared["needsInsert"]?.boolValue == true {
            try checkClaim(tab, params)
            if !value.isEmpty { try await surface.cliInsertText(value) }
            let current = try await runScript(surface, CLIControlPageScripts.readValueScript(ref: ref, selector: nil,
                expectedGeneration: target.generation), ref: ref)
            filled = current["value"]?.stringValue == value
            guard filled else {
                throw CLIControlErrorBody(.invalidRequest, "The page changed the inserted value. The action was not repeated.")
            }
        }
        var result = Self.pageSummary(tab, surface).objectValue ?? [:]
        result["filled"] = .bool(filled)
        return .object(result)
    }

    private func typeTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params, enforceClaim: true)
        let text: String = try params.required("text")
        try await focusIfRequested(tab, surface, params, action: .tabsType)
        try await surface.cliInsertText(text)
        var result = Self.pageSummary(tab, surface).objectValue ?? [:]
        result["typedLength"] = .int(Int64(text.count))
        return .object(result)
    }

    private func pressTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params, enforceClaim: true)
        let event = try Self.keyEvent(key: try params.required("key"), modifiers: try params.stringArray("modifiers") ?? [])
        try await focusIfRequested(tab, surface, params, action: .tabsPress)
        try await surface.cliDispatchKeyPress(event)
        try await Task.sleep(for: .milliseconds(50))
        var result = Self.pageSummary(tab, surface).objectValue ?? [:]
        result["key"] = .string(event.key)
        result["modifiers"] = .array(event.modifiers.map { .string($0) })
        return .object(result)
    }

    /// Parses `Meta+a`, `Shift+Tab` or a lone `+`; explicit modifiers are added to the combo's.
    static func keyEvent(key: String, modifiers: [String]) throws -> BrowserCLIKeyEvent {
        var parts = key.count > 1 ? key.split(separator: "+", omittingEmptySubsequences: false).map(String.init) : [key]
        if parts.count > 1, parts.last == "", parts.dropLast().last == "" { parts = Array(parts.dropLast(2)) + ["+"] }
        guard let name = parts.last, !name.isEmpty else { throw CLIControlErrorBody(.invalidParams, "Missing key name") }
        let event = BrowserCLIKeyEvent(key: name, modifiers: modifiers + parts.dropLast())
        guard BrowserCLIKeyDescriptor(event) != nil else {
            throw CLIControlErrorBody(.invalidParams, "Unknown key or modifier in \(key)")
        }
        return event
    }

    private func focusIfRequested(_ tab: CLIControlTabEntry, _ surface: ControlSurface, _ params: CLIControlParams,
                                  action: CLIControlMethod) async throws {
        guard params.values["ref"] != nil || params.values["selector"] != nil else { return }
        let target = try await readyTarget(tab, surface, params, action: action)
        _ = try await runScript(surface, CLIControlPageScripts.resolveElementScript(
            ref: target.ref, selector: nil, expectedGeneration: target.generation, requireFocus: true), ref: target.ref)
        try checkClaim(tab, params)
    }

    private struct Target {
        let ref: String
        let generation: String
        let x: Double
        let y: Double
    }

    /// Only probes may repeat. Never retry a click, focus, keystroke or insertion.
    private func readyTarget(_ tab: CLIControlTabEntry, _ surface: ControlSurface, _ params: CLIControlParams,
                             action: CLIControlMethod) async throws -> Target {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(try timeout(params)))
        let generation = surface.documentGeneration
        let strict = try params.bool("strict") == true
        let selector = try params.string("selector")
        var reference = try params.string("ref")
        var expected = try params.string("generation")
        var previous: CLIControlJSONValue?
        var pointer: Target?
        var reason = "The target is moving."
        while ContinuousClock.now < deadline {
            try Self.check(surface)
            guard surface.documentGeneration == generation, tab.window.session.surface(for: tab.occurrenceID) === surface else {
                throw CLIControlErrorBody(.staleRef, "The document changed before the action.")
            }
            try checkClaim(tab, params)
            guard limit?.admits(tab) ?? true else { throw CLIControlLimit.denied }
            do {
                if params.values["role"] != nil {
                    var values = params.values
                    values["strict"] = true
                    values["maxElements"] = 2
                    let result = try await outline(CLIControlParams(values), tab: tab, surface: surface, find: true)
                    guard let resolved = result["elements"]?[0]?["ref"]?.stringValue else {
                        throw CLIControlErrorBody(.notFound, "No element matches.")
                    }
                    reference = resolved
                    expected = result["generation"]?.stringValue
                }
                let candidate = nextElementID
                nextElementID += 1
                let script = CLIControlPageScripts.resolveElementScript(ref: reference, selector: selector,
                    expectedGeneration: expected, focus: false, strict: strict, click: [.tabsClick, .tabsDrag, .tabsHover].contains(action),
                    probeID: candidate, writing: action == .tabsFill || action == .tabsType)
                let value = try await runScript(surface, script, ref: reference)
                guard let ref = value["ref"]?.stringValue, let key = value["generation"]?.stringValue,
                      let x = value["x"]?.doubleValue, let y = value["y"]?.doubleValue, x.isFinite, y.isFinite else {
                    throw CLIControlErrorBody(.internalError, "Invalid target position.")
                }
                if let previous, ["ref", "generation", "x", "y", "width", "height"].allSatisfy({ previous[$0] == value[$0] }) {
                    try Self.check(surface)
                    try checkClaim(tab, params)
                    guard generation == surface.documentGeneration, tab.window.session.surface(for: tab.occurrenceID) === surface,
                          limit?.admits(tab) ?? true else { throw CLIControlErrorBody(.staleRef, "The target changed.") }
                    if ContinuousClock.now >= deadline { break }
                    let target = Target(ref: ref, generation: key, x: x, y: y)
                    if action != .tabsClick || (pointer?.ref == ref && pointer?.x == x && pointer?.y == y) { return target }
                    // Hover can open an overlay. Hit-test again before the only press.
                    try await surface.cliPositionPointer(x: x, y: y)
                    pointer = target
                }
                reason = "The target is moving."
                previous = value
            } catch let error as CLIControlErrorBody where error.knownCode == .notFound {
                reason = error.message
                previous = nil
            }
            try await Task.sleep(until: min(deadline, .now.advanced(by: .milliseconds(previous == nil ? 100 : 45))), clock: .continuous)
        }
        throw CLIControlErrorBody(.timeout, "Timed out waiting for the target. \(reason)")
    }

    // MARK: Helpers

    static func pageSummary(_ tab: CLIControlTabEntry, _ surface: ControlSurface) -> CLIControlJSONValue {
        let state = surface.navigationState
        let id = CLIControlJSONValue.string(tab.tabID.rawValue.uuidString)
        guard surface.cliAccess != .restricted else {
            return ["id": id, "url": "", "title": "", "loading": .bool(state.isLoading), "restricted": true]
        }
        return ["id": id, "url": .string((surface.currentURL ?? state.committedURL)?.absoluteString ?? ""),
                "title": .string(state.title ?? ""), "loading": .bool(state.isLoading)]
    }

    /// Runs a page script and maps its `{ error, message }` replies to protocol errors.
    func runScript(_ surface: ControlSurface, _ script: String, ref: String? = nil) async throws -> CLIControlJSONValue {
        let result = try await surface.cliEvaluateJavaScript(script, awaitPromise: false)
        if let exception = result.exceptionMessage { throw CLIControlErrorBody(.pageException, exception) }
        let value = Self.decodeJSON(result.valueJSON)
        if let code = value["error"]?.stringValue {
            throw Self.scriptError(code: code, message: value["message"]?.stringValue ?? "", ref: ref)
        }
        return value
    }

    /// Messages the page scripts may relay as they are.
    private static let scriptMessages: Set<String> = [
        "Refs look like @e3, or @f1e2 inside a frame.", "Give a ref or a selector.", "No element matches the selector.",
        "The element did not keep focus.", "More than one element matches.", "The element is hidden, disabled or covered.",
        "The element is hidden.", "The element is covered.", "The element is disabled.",
        "The element is read-only.", "The element is animating.", "Choose an enabled file input.",
        "This file input accepts only one file.", "The page rejected the drag or drop.",
        "Choose two distinct targets in the same document.", "Keep both drag targets visible and unobstructed.",
        "No frame matches the origin and name.", "Multiple frames match. Specify a unique frame name.",
        "The control cannot be clicked.",
        "The file input rejected the attachment.", "The page origin changed.",
        "Hidden and file inputs cannot be filled.", "The control rejected the value.",
        "The element is disabled or read-only.", "No option matches the value.",
        "The element is not a form control or editable region.", "Invalid CSS selector",
    ]

    /// Page scripts run where the page can tamper with them, so an unexpected message is replaced
    /// by a fixed one: page text never reaches the caller as if Circa had written it.
    static func scriptError(code: String, message: String, ref: String?) -> CLIControlErrorBody {
        let known = scriptMessages.contains(message) ? message : nil
        switch code {
        case "stale_ref":
            return CLIControlErrorBody(.staleRef, "Ref \(ref ?? "") does not belong to the current page; take a new snapshot.")
        case "not_found": return CLIControlErrorBody(.notFound, known ?? "No element matches.")
        case "invalid_params": return CLIControlErrorBody(.invalidParams, known ?? "Invalid CSS selector or ref.")
        default: return CLIControlErrorBody(.internalError, "The page script failed.")
        }
    }

    static func decodeJSON(_ text: String) -> CLIControlJSONValue {
        (try? JSONDecoder().decode(CLIControlJSONValue.self, from: Data(text.utf8))) ?? .null
    }

    func timeout(_ params: CLIControlParams) throws -> Int {
        let value = try params.int("timeoutMs") ?? Int64(Self.defaultTimeoutMs)
        guard (1...Int64(Self.maximumTimeoutMs)).contains(value) else {
            throw CLIControlErrorBody(.invalidParams, "timeoutMs must be between 1 and \(Self.maximumTimeoutMs)")
        }
        return Int(value)
    }

    /// Waits until `url` committed and finished loading. A redirect commits another address:
    /// once any document settled after a short grace period, waiting stops there.
    private func waitForNavigation(_ surface: ControlSurface, to url: URL, timeoutMs: Int) async throws {
        let start = ContinuousClock.now
        let deadline = start.advanced(by: .milliseconds(timeoutMs))
        var started = false
        while true {
            try Self.check(surface)
            let state = surface.navigationState
            started = started || state.isLoading
            if !state.isLoading, BrowserScriptingController.isSameDocument(state.committedURL, url) { return }
            if !state.isLoading, state.committedURL != nil, start.duration(to: .now) > .seconds(1),
               started || !Self.showsPlaceholder(surface) { return }
            if !state.isLoading, start.duration(to: .now) > .milliseconds(300) { try await Self.checkLoadError(surface) }
            guard ContinuousClock.now < deadline else {
                throw CLIControlErrorBody(.timeout, "The page did not load within \(timeoutMs) ms.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func waitForLoad(_ surface: ControlSurface, timeoutMs: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMs))
        while surface.navigationState.isLoading {
            try Self.check(surface)
            guard ContinuousClock.now < deadline else {
                throw CLIControlErrorBody(.timeout, "The page did not finish loading within \(timeoutMs) ms.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Wakes a sleeping page and waits for a document control can act on. A page that was already
    /// live is ready as soon as it has one, even while it still loads; a page that had to be created
    /// or brought back must finish loading first.
    private func awaitDocument(_ surface: ControlSurface, storedURL: URL, created: Bool,
                               deadline: ContinuousClock.Instant, timeoutMs: Int) async throws {
        try Self.check(surface)
        let generation = surface.documentGeneration
        let waking = try surface.cliWakePage()
        let fresh = created || waking
        var started = false
        var idleSince: ContinuousClock.Instant?
        while true {
            try Self.check(surface)
            let isLoading = surface.navigationState.isLoading
            let isCurrent = !waking || surface.documentGeneration != generation
            let isPlaceholder = Self.showsPlaceholder(surface, storedURL: fresh ? storedURL : nil)
            if surface.cliAccess == .allowed, isCurrent, !isPlaceholder, !(fresh && isLoading) { return }
            let now = ContinuousClock.now
            started = started || isLoading
            if isLoading { idleSince = nil } else if idleSince == nil { idleSince = now }
            if let idleSince, idleSince.duration(to: now) > .milliseconds(300) { try await Self.checkLoadError(surface) }
            if started, let idleSince, idleSince.duration(to: now) > .seconds(1) { throw Self.loadFailed }
            guard now < deadline else {
                throw CLIControlErrorBody(.timeout, "The page did not load within \(timeoutMs) ms.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    static let loadFailed = CLIControlErrorBody(.notFound, "The page could not be loaded.")

    /// Ends a wait as soon as the engine shows its error page, instead of running into the timeout.
    private static func checkLoadError(_ surface: ControlSurface) async throws {
        guard await surface.cliShowsLoadError() else { return }
        try check(surface)
        throw loadFailed
    }

    /// Whether the surface still shows the blank document it was created with, while another page is
    /// on its way or expected.
    private static func showsPlaceholder(_ surface: ControlSurface, storedURL: URL? = nil) -> Bool {
        isPlaceholder(committed: surface.navigationState.committedURL, expected: [surface.currentURL, storedURL])
    }

    static func isPlaceholder(committed: URL?, expected: [URL?]) -> Bool {
        func isBlank(_ url: URL) -> Bool { url.absoluteString == "about:blank" }
        guard let committed, isBlank(committed) else { return false }
        return expected.contains { $0.map { !isBlank($0) } ?? false }
    }

    /// Called before every step: the request still runs, the tab still exists, and the page is not
    /// (about to become) one control may not touch.
    private static func check(_ surface: ControlSurface) throws {
        try Task.checkCancellation()
        guard !surface.isDisposed else { throw CLIControlErrorBody(.notFound, "The tab was closed.") }
        guard surface.cliAccess != .restricted else { throw BrowserCLIControlError.restrictedPage }
        if javaScriptDialog(ObjectIdentifier(surface)) != nil { throw BrowserCLIControlError.dialogOpen }
    }

    /// Only web pages may be opened from the command line.
    static func validateNavigationURL(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else {
            throw CLIControlErrorBody(.invalidParams, "Not an absolute URL: \(trimmed)")
        }
        guard scheme == "http" || scheme == "https" else {
            throw CLIControlErrorBody(.navigationBlocked, "Only http and https pages can be opened; \(scheme): is refused.")
        }
        guard BrowserNavigableURL.isShellNavigable(url) else {
            throw CLIControlErrorBody(.navigationBlocked, "This address cannot be opened.")
        }
        return url
    }

    // MARK: Targets

    func resolveTab(_ params: CLIControlParams) async throws -> (CLIControlTabEntry, CLIControlInventory) {
        let inventory = try await makeInventory()
        let reference = try params.string("tab") ?? params.string("id")
        if let limit {
            guard let tab = try? inventory.tab(reference), limit.admits(tab) else { throw CLIControlLimit.denied }
            return (tab, inventory)
        }
        let tab = try inventory.tab(reference)
        return (tab, inventory)
    }

    /// The tab's live surface, for commands that do not read the page. A tab without one (never
    /// loaded, or suspended to save memory) gets one in the background, in its Space's profile; the
    /// window's visible Space and selected tab do not change. `created` tells that it was just made.
    /// Ends with the checks of `check`, so a caller may act at once.
    func liveSurface(_ params: CLIControlParams, enforceClaim: Bool = false) async throws
        -> (tab: CLIControlTabEntry, surface: ControlSurface, created: Bool) {
        let (tab, _) = try await resolveTab(params)
        if enforceClaim { try checkClaim(tab, params) }
        guard !Self.isRestricted(tab) else { throw BrowserCLIControlError.restrictedPage }
        let session = tab.window.session
        if let surface = session.surface(for: tab.occurrenceID) {
            try Self.check(surface)
            return (tab, surface, false)
        }
        let made = await session.materializeSurfaceForControl(occurrenceID: tab.occurrenceID, spaceID: tab.spaceID, url: tab.url)
        try Task.checkCancellation()
        guard let made else { throw CLIControlErrorBody(.notFound, "The tab could not be loaded.") }
        try Self.check(made)
        return (tab, made, true)
    }

    /// The tab's surface once its page is ready to be read or acted on.
    func resolveTabSurface(_ params: CLIControlParams, enforceClaim: Bool = false) async throws -> (CLIControlTabEntry, ControlSurface) {
        let timeoutMs = try timeout(params)
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMs))
        let (tab, surface, created) = try await liveSurface(params, enforceClaim: enforceClaim)
        try await awaitDocument(surface, storedURL: tab.url, created: created, deadline: deadline, timeoutMs: timeoutMs)
        return (tab, surface)
    }

    func makeInventory() async throws -> CLIControlInventory {
        // Control can start before restored windows exist; answer once startup finished.
        await app?.waitForScriptingStartup()
        guard let app, let environment = app.environment, !app.isPreparingToQuit else {
            throw CLIControlErrorBody(.controlDisabled, "Circa is not ready.")
        }
        await app.windows.waitForPendingCommands()
        let controllers = app.windows.windows.values.filter { controller in
            !controller.isPrivateWindow && app.privateWindows[controller.id] == nil && !controller.session.isClosed
                && controller.acceptsCommands
        }
        for controller in controllers { await controller.session.waitForPendingCommands() }
        let document = await environment.store.sessionDocument()
        // The last suspension before the caller acts.
        try Task.checkCancellation()
        if limit?.expired == true { throw CLIControlLimit.denied }
        try sessions.synchronize(with: document, in: limitMarker?.deletingLastPathComponent())
        let front = app.windows.selectedWindowID
        let frontIsPrivate = front.map { app.privateWindows[$0] != nil || app.windows.windows[$0]?.isPrivateWindow == true } ?? false
        return CLIControlInventory(document: document, controllers: controllers, frontmost: front, frontmostIsPrivate: frontIsPrivate)
    }
}

// MARK: - Inventory model

struct CLIControlTabEntry {
    let tabID: TabID
    let occurrenceID: TabOccurrenceID
    let spaceID: SpaceID
    let profileID: ProfileID?
    let url: URL
    let record: BrowserOrganizedTab?
    let window: CLIControlInventory.Window
}

/// A consistent view of non-private windows, Spaces and tabs, from the main store's session
/// document and the live window controllers.
@MainActor
struct CLIControlInventory {
    @MainActor
    struct Window {
        let id: WindowID
        let controller: OrbitWindowController
        let activeSpaceID: SpaceID
        let selectedOccurrenceID: TabOccurrenceID?
        let isStandalone: Bool
        var session: BrowserWindowSession<ActiveEngine.Surface> { controller.session }
    }
    typealias Space = BrowserSpace

    let profiles: [BrowserProfile]
    let spaces: [BrowserSpace]
    /// Frontmost non-private window first.
    let windows: [Window]
    let tabs: [CLIControlTabEntry]
    /// A private window is in front: nothing may stand in for "the frontmost window".
    let frontmostIsPrivate: Bool

    var frontmost: Window? { frontmostIsPrivate ? nil : windows.first }

    init(document: BrowserSessionDocument, controllers: [OrbitWindowController], frontmost: UUID?, frontmostIsPrivate: Bool = false) {
        self.frontmostIsPrivate = frontmostIsPrivate
        profiles = document.profiles
        spaces = document.spaces
        let ordered = controllers.sorted {
            if $0.id == frontmost { return true }
            if $1.id == frontmost { return false }
            return $0.id.uuidString < $1.id.uuidString
        }
        var windows: [Window] = []
        for controller in ordered {
            guard let snapshot = controller.session.snapshot,
                  let model = document.windows.first(where: { $0.id == snapshot.id }) else { continue }
            let selected = model.spaces.first { $0.spaceID == model.activeSpaceID }?.selectedOccurrenceID
            windows.append(Window(id: snapshot.id, controller: controller, activeSpaceID: model.activeSpaceID,
                                  selectedOccurrenceID: selected, isStandalone: snapshot.isStandalone))
        }
        self.windows = windows
        let records = Dictionary(document.organization.tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let profileBySpace = Dictionary(document.spaces.map { ($0.id, $0.profileID) }, uniquingKeysWith: { first, _ in first })
        var tabs: [CLIControlTabEntry] = []
        for window in windows {
            guard let model = document.windows.first(where: { $0.id == window.id }) else { continue }
            let occurrences = Dictionary(document.tabs.filter { $0.windowID == window.id }.map { ($0.occurrenceID, $0) },
                                         uniquingKeysWith: { first, _ in first })
            for space in model.spaces {
                for occurrenceID in space.occurrenceIDs {
                    guard let tab = occurrences[occurrenceID] else { continue }
                    tabs.append(CLIControlTabEntry(tabID: tab.id, occurrenceID: occurrenceID, spaceID: space.spaceID,
                        profileID: profileBySpace[space.spaceID], url: tab.url, record: records[tab.id], window: window))
                }
            }
        }
        self.tabs = tabs
    }

    func isActive(_ tab: CLIControlTabEntry) -> Bool {
        tab.window.activeSpaceID == tab.spaceID && tab.window.selectedOccurrenceID == tab.occurrenceID
    }

    func activeTab(in window: Window) -> CLIControlTabEntry? {
        tabs.first { $0.window.id == window.id && isActive($0) }
    }

    private func requireNonPrivateFront(_ target: String) throws {
        guard frontmostIsPrivate else { return }
        throw CLIControlErrorBody(.privateWindowForbidden,
            "The frontmost window is private and cannot be controlled; pass a \(target) id.")
    }

    /// By ID (or unique ID prefix of at least 6 characters); nil means the frontmost window.
    func window(_ reference: String?) throws -> Window {
        guard let reference else {
            try requireNonPrivateFront("window")
            guard let front = windows.first else { throw CLIControlErrorBody(.notFound, "No browser window is open.") }
            return front
        }
        let matches = windows.filter { Self.matches($0.id.rawValue, reference) }
        guard matches.count == 1 else {
            throw CLIControlErrorBody(matches.isEmpty ? .notFound : .invalidParams,
                matches.isEmpty ? "No window \(reference)." : "Window \(reference) is ambiguous.")
        }
        return matches[0]
    }

    /// By ID, unique ID prefix, or name (case-insensitive).
    func space(_ reference: String) throws -> BrowserSpace {
        if let exact = spaces.first(where: { $0.id.rawValue.uuidString.lowercased() == reference.lowercased() }) { return exact }
        let byName = spaces.filter { $0.name.compare(reference, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        if byName.count == 1 { return byName[0] }
        if byName.count > 1 { throw CLIControlErrorBody(.invalidParams, "Several Spaces are named \(reference); use its id.") }
        let byPrefix = spaces.filter { Self.matches($0.id.rawValue, reference) }
        guard byPrefix.count == 1 else {
            throw CLIControlErrorBody(byPrefix.isEmpty ? .notFound : .invalidParams,
                byPrefix.isEmpty ? "No Space \(reference)." : "Space \(reference) is ambiguous.")
        }
        return byPrefix[0]
    }

    /// By occurrence ID, then tab ID (preferring the frontmost window), or a unique prefix of
    /// either; nil means the active tab of the frontmost window.
    func tab(_ reference: String?) throws -> CLIControlTabEntry {
        guard let reference else {
            try requireNonPrivateFront("tab")
            guard let front = windows.first, let active = activeTab(in: front) else {
                throw CLIControlErrorBody(.notFound, "No active tab; pass a tab id.")
            }
            return active
        }
        let lower = reference.lowercased()
        if let exact = tabs.first(where: { $0.occurrenceID.rawValue.uuidString.lowercased() == lower }) { return exact }
        if let exact = tabs.first(where: { $0.tabID.rawValue.uuidString.lowercased() == lower }) { return exact }
        let matches = tabs.filter { Self.matches($0.occurrenceID.rawValue, reference) || Self.matches($0.tabID.rawValue, reference) }
        let distinct = Set(matches.map(\.tabID))
        guard distinct.count == 1, let first = matches.first else {
            throw CLIControlErrorBody(matches.isEmpty ? .notFound : .invalidParams,
                matches.isEmpty ? "No tab \(reference) (private windows are never listed)." : "Tab \(reference) is ambiguous.")
        }
        return first
    }

    static func matches(_ id: UUID, _ reference: String) -> Bool {
        let lower = reference.lowercased()
        let full = id.uuidString.lowercased()
        return full == lower || (lower.count >= 6 && full.hasPrefix(lower))
    }
}

// MARK: - Parameters

struct CLIControlParams {
    let values: [String: CLIControlJSONValue]
    init(_ values: [String: CLIControlJSONValue]) { self.values = values }

    private func present(_ key: String) -> CLIControlJSONValue? {
        guard let value = values[key], !value.isNull else { return nil }
        return value
    }

    func string(_ key: String) throws -> String? {
        guard let value = present(key) else { return nil }
        guard let text = value.stringValue else { throw CLIControlErrorBody(.invalidParams, "\(key) must be a string") }
        return text
    }

    func required(_ key: String) throws -> String {
        guard let text = try string(key) else { throw CLIControlErrorBody(.invalidParams, "Missing \(key)") }
        return text
    }

    func bool(_ key: String) throws -> Bool? {
        guard let value = present(key) else { return nil }
        guard let flag = value.boolValue else { throw CLIControlErrorBody(.invalidParams, "\(key) must be true or false") }
        return flag
    }

    func int(_ key: String) throws -> Int64? {
        guard let value = present(key) else { return nil }
        guard let number = value.intValue else { throw CLIControlErrorBody(.invalidParams, "\(key) must be an integer") }
        return number
    }

    func double(_ key: String) throws -> Double? {
        guard let value = present(key) else { return nil }
        guard let number = value.doubleValue, number.isFinite else { throw CLIControlErrorBody(.invalidParams, "\(key) must be a number") }
        return number
    }

    func stringArray(_ key: String) throws -> [String]? {
        guard let value = present(key) else { return nil }
        guard let items = value.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
            throw CLIControlErrorBody(.invalidParams, "\(key) must be a list of strings")
        }
        return items.compactMap(\.stringValue)
    }
}
