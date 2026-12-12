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
        case .tabsDialog, .tabsClick, .tabsFill, .tabsType, .tabsPress, .tabsReload, .tabsNavigate, .tabsActivate, .tabsClose:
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

    func isolate(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let name = try params.required("name").trimmingCharacters(in: .whitespacesAndNewlines)
        let before = try await makeInventory()
        let window = try before.window(nil)
        guard !window.isStandalone, !name.isEmpty, name.count <= 64,
              !before.spaces.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
              !before.profiles.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw CLIControlErrorBody(.invalidParams, "Use a regular window and a new Space and profile name (1–64 characters).")
        }
        window.session.createSpace(name: name, newProfileName: name)
        await window.session.waitForPendingCommands()
        let after = try await makeInventory()
        guard let created = after.spaces.first(where: { $0.name == name }),
              !before.profiles.contains(where: { $0.id == created.profileID }) else {
            throw CLIControlErrorBody(.internalError, "Could not create an isolated Space.")
        }
        return ["spaceID": .string(created.id.rawValue.uuidString), "profileID": .string(created.profileID.rawValue.uuidString)]
    }
}
