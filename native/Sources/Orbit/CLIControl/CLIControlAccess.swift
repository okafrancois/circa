import BrowserCore
import BrowserEngine
import BrowserShell
import Foundation

/// A ceiling on every admitted peer, independent of caller-supplied session names.
struct CLIControlLimit: Sendable {
    let deadline: ContinuousClock.Instant
    var readOnly = true
    var occurrence: UUID?
    var space: UUID?
    var origin: String?

    static let denied = CLIControlErrorBody(.unauthorized, "Outside the command-line access limit. Reset control in Settings.")
    var expired: Bool { .now >= deadline }

    static func webOrigin(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host(percentEncoded: true)?.lowercased(), !host.isEmpty else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { return nil }
        return "\(scheme)://\(host):\(port)"
    }

    static func parseOrigin(_ raw: String) throws -> String {
        guard let url = URL(string: raw), let origin = webOrigin(url), url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, ["", "/"].contains(url.path(percentEncoded: true)) else {
            throw CLIControlErrorBody(.invalidParams, "Expected an HTTP(S) origin without a path, credentials, query or fragment.")
        }
        return origin
    }

    func allowsURL(_ url: URL) -> Bool { !expired && (origin == nil || Self.webOrigin(url) == origin) }

    @MainActor func admits(_ tab: CLIControlTabEntry) -> Bool {
        guard !expired, occurrence == nil || occurrence == tab.occurrenceID.rawValue,
              space == nil || space == tab.spaceID.rawValue else { return false }
        guard origin != nil else { return true }
        let surface = tab.window.session.surface(for: tab.occurrenceID)
        return [tab.url, tab.record?.url, surface?.currentURL, surface?.navigationState.url,
                surface?.navigationState.committedURL].compactMap { $0 }.allSatisfy(allowsURL)
    }

    func authorize(_ method: CLIControlMethod) throws {
        if [.hello, .methods, .status, .accessStatus].contains(method) { return }
        guard !expired else { throw Self.denied }
        switch method {
        case .tabsList, .tabsRead, .tabsSnapshot, .tabsFind, .tabsGet, .tabsIs, .tabsNetwork, .tabsWait, .tabsWatch: return
        case .tabsDownloads, .tabsPdf, .tabsScreenshot:
            // Downloads can predate navigation, and images may include other origins.
            guard origin == nil else { throw Self.denied }
        case .tabsOpen:
            guard !readOnly, occurrence == nil, origin == nil else { throw Self.denied }
        case .tabsViewport, .tabsDialog, .tabsHover, .tabsDrag, .tabsClick, .tabsFill, .tabsType, .tabsPress, .tabsReload, .tabsNavigate, .tabsActivate, .tabsClose:
            guard !readOnly, origin == nil else { throw Self.denied }
        default: throw Self.denied
        }
    }
}

extension CLIControlRouter {
    func configureLimit(in root: URL) {
        let marker = root.appendingPathComponent("CircaControl.limited")
        limitMarker = marker
        // Never restore broader access after a restart. No scope or page data is persisted.
        if FileManager.default.fileExists(atPath: marker.path) { limit = .init(deadline: .now) }
    }

    func resetLimit() {
        if let marker = limitMarker, FileManager.default.fileExists(atPath: marker.path) {
            do { try FileManager.default.removeItem(at: marker) }
            catch { limit = .init(deadline: .now); return }
        }
        limit = nil
    }

    func limitAccess(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let ttl = try params.int("ttl") ?? 0
        let origin = try params.string("origin").map(CLIControlLimit.parseOrigin)
        let readOnly = try params.bool("readOnly") ?? false
        var policy = CLIControlLimit(deadline: .now.advanced(by: .seconds(ttl)), readOnly: readOnly || origin != nil, origin: origin)
        if params.values["space"] != nil || params.values["tab"] != nil {
            let inventory = try await makeInventory()
            if let space = try params.string("space") { policy.space = try inventory.space(space).id.rawValue }
            if let ref = try params.string("tab") {
                let tab = try inventory.tab(ref)
                guard policy.admits(tab) else { throw CLIControlLimit.denied }
                policy.occurrence = tab.occurrenceID.rawValue
            }
        }
        try Task.checkCancellation()
        guard limit == nil, !policy.expired, activeRequests == 1, let marker = limitMarker else {
            throw CLIControlErrorBody(.unauthorized, "Stop concurrent commands before limiting access.")
        }
        do { try Data("limited\n".utf8).write(to: marker, options: .withoutOverwriting) }
        catch { throw CLIControlErrorBody(.internalError, "Cannot save the command-line limit.") }
        limit = policy
        diffs = .init()
        return accessStatus()
    }

    func accessStatus() -> CLIControlJSONValue {
        guard let limit else { return ["limited": false, "expired": false] }
        let remaining = ContinuousClock.now.duration(to: limit.deadline).components
        return ["limited": true, "expired": .bool(limit.expired), "readOnly": .bool(limit.readOnly),
                "remainingSeconds": .int(max(0, remaining.seconds + (remaining.attoseconds > 0 ? 1 : 0))),
                "tab": limit.occurrence.map { .string($0.uuidString) } ?? .null,
                "space": limit.space.map { .string($0.uuidString) } ?? .null,
                "origin": limit.origin.map { .string($0) } ?? .null]
    }

    func isolationRecord(_ id: SpaceID) -> BrowserCLIIsolation? {
        guard let root = limitMarker?.deletingLastPathComponent() else { return nil }
        return try? BrowserCLIIsolation.load(id, root: root)
    }

    func isolate(_ params: CLIControlParams, session: Bool = false) async throws -> CLIControlJSONValue {
        let name = try params.required(session ? "session" : "name").trimmingCharacters(in: .whitespacesAndNewlines)
        let persistent = try params.bool("persistent") == true
        let activate = try params.bool("activate") ?? false
        guard !changingIsolation, let root = limitMarker?.deletingLastPathComponent(), let environment = app?.environment else {
            throw CLIControlErrorBody(.invalidRequest, "Cannot create an isolated Space right now.")
        }
        changingIsolation = true
        defer { changingIsolation = false }
        let inventory = try await makeInventory()
        let window = try inventory.window(nil)
        guard !window.isStandalone else { throw CLIControlErrorBody(.invalidParams, "Use a regular window.") }
        if session {
            _ = try CLIControlSessionRegistry.validate(name)
            guard temporarySessions[name] == nil, sessions.persistent[name] == nil, sessions.claimedTabs(for: name).isEmpty else {
                throw CLIControlErrorBody(.invalidParams, "This session is already in use.")
            }
        }
        let pair: BrowserCLIIsolation
        do { pair = try await environment.store.createCLIIsolation(name: name, root: root) }
        catch BrowserStoreError.invalidSpaceName {
            throw CLIControlErrorBody(.invalidParams, "Use a new Space and profile name (1–64 characters).")
        }
        if persistent {
            do {
                try sessions.bind(pair)
            } catch {
                // A failed binding must never route the next open to a user's Space.
                await environment.refreshSettingsCatalog()
                try await removeIsolation(pair)
                throw error
            }
        } else if session {
            temporarySessions[name] = pair
        }
        await environment.refreshSettingsCatalog()
        try Task.checkCancellation()
        if activate { await window.session.showForControl(spaceID: pair.spaceID) }
        var result: [String: CLIControlJSONValue] = ["spaceID": .string(pair.spaceID.rawValue.uuidString),
            "profileID": .string(pair.profileID.rawValue.uuidString), "active": .bool(window.session.snapshot?.activeSpaceID == pair.spaceID)]
        if session {
            result["session"] = .string(name)
            result["temporary"] = .bool(!persistent)
            result["persistent"] = .bool(persistent)
        }
        return .object(result)
    }

    func destroyIsolation(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        guard !changingIsolation, let id = UUID(uuidString: try params.required("spaceID")),
              let profile = UUID(uuidString: try params.required("profileID")),
              let pair = isolationRecord(SpaceID(id)), pair.profileID.rawValue == profile else {
            throw CLIControlErrorBody(.invalidParams, "Use both full IDs of a Space created by this version of isolate.")
        }
        changingIsolation = true
        defer { changingIsolation = false }
        try await removeIsolation(pair)
        temporarySessions = temporarySessions.filter { $0.value.spaceID != pair.spaceID }
        if sessions.persistent[pair.name]?.spaceID == pair.spaceID { try sessions.removeSession(pair.name) }
        return ["spaceID": .string(id.uuidString), "profileID": .string(profile.uuidString), "destroyed": true]
    }

    func removeIsolation(_ pair: BrowserCLIIsolation) async throws {
        guard limit == nil, let root = limitMarker?.deletingLastPathComponent(),
              let record = isolationRecord(pair.spaceID), record.profileID == pair.profileID, record.name == pair.name,
              let environment = app?.environment else { throw CLIControlLimit.denied }
        let inventory = try await makeInventory()
        guard inventory.profiles.contains(where: { $0.id == pair.profileID && $0.name == pair.name }),
              !inventory.spaces.contains(where: { $0.profileID == pair.profileID && $0.id != pair.spaceID }) else {
            throw CLIControlErrorBody(.invalidRequest, "The isolated profile changed or is shared. Use Settings.")
        }
        if inventory.spaces.contains(where: { $0.id == pair.spaceID }) {
            do {
                try await environment.store.validateCLIIsolation(pair)
                try Task.checkCancellation()
                try record.markRemoval(in: root)
                try await environment.removeSpaceFromSettings(pair.spaceID, expectedProfileID: pair.profileID, isolation: pair)
            } catch {
                throw CLIControlErrorBody(.invalidRequest, "Close tabs and windows in this Space first. Renamed or shared profiles require Settings.")
            }
        } else if !record.removalStarted {
            throw CLIControlErrorBody(.invalidRequest, "The original Space is gone. Use Settings to manage this profile.")
        }
        // If a previous attempt removed the Space, resume only the recorded profile.
        try Task.checkCancellation()
        do { try await environment.removeProfileFromSettings(pair.profileID) }
        catch { throw CLIControlErrorBody(.invalidRequest, "The Space was removed. Retry profile removal or use Settings.") }
        try pair.forget(in: root)
    }
}
