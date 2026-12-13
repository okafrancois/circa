import BrowserCore
import Foundation

/// Named command-line sessions and the tabs they claim.
///
/// A claim is advisory between cooperating callers: a caller that names its session cannot
/// change or close another session's tabs, and `sessions.close` closes only the tabs its session
/// claimed, never unclaimed tabs. Only explicit persistent sessions recover their claims.
@MainActor
final class CLIControlSessionRegistry {
    /// Error code returned when a session acts on a tab another session claimed.
    static let tabClaimedCode = "tabClaimed"
    static let maximumNameLength = 64

    private var tabsBySession: [String: Set<UUID>] = [:]
    private var ownerByTab: [UUID: String] = [:]
    private var root: URL?
    private(set) var persistent: [String: BrowserCLIIsolation] = [:]
    private(set) var unavailable = Set<String>()

    private static let storageError = CLIControlErrorBody(.internalError, "Cannot read or save persistent CLI sessions.")

    /// Bind one certificate to a session. Persist before exposing the new binding.
    func bind(_ pair: BrowserCLIIsolation) throws {
        let name = try Self.validate(pair.name)
        guard persistent[name] == nil, tabsBySession[name] == nil else {
            throw CLIControlErrorBody(.invalidParams, "This session is already in use.")
        }
        var proposed = persistent
        proposed[name] = pair
        try save(proposed, claims: tabsBySession)
        persistent = proposed
    }

    private func save(_ pairs: [String: BrowserCLIIsolation], claims: [String: Set<UUID>]) throws {
        guard let root else { throw Self.storageError }
        do {
            try BrowserCLISession.save(pairs.values.map { .init(isolation: $0, tabIDs: claims[$0.name] ?? []) }, in: root)
        } catch { throw Self.storageError }
    }

    /// The first inventory follows startup and includes all restored model tabs.
    /// No matching by URL, title, ordinal or name. Missing or moved tabs lose their
    /// claims. A changed pair stays reserved until close, to prevent a silent switch
    /// to the user's active Space when a saved session can no longer be resumed.
    func synchronize(with document: BrowserSessionDocument, in directory: URL?) throws {
        if root == nil, let directory {
            let entries: [BrowserCLISession]
            do { entries = try BrowserCLISession.load(in: directory) }
            catch { throw Self.storageError }
            var restored: [String: BrowserCLIIsolation] = [:]
            var owners: [UUID: String] = [:]
            var invalid = Set<String>()
            for entry in entries {
                let pair = entry.isolation
                guard (try? Self.validate(pair.name)) != nil, restored[pair.name] == nil,
                      tabsBySession[pair.name] == nil else { throw Self.storageError }
                restored[pair.name] = pair
                if pair.removalStarted || (try? BrowserCLIIsolation.load(pair.spaceID, root: directory)) != pair {
                    invalid.insert(pair.name)
                }
                for id in entry.tabIDs {
                    guard owners[id] == nil, ownerByTab[id] == nil else { throw Self.storageError }
                    owners[id] = pair.name
                }
            }
            persistent = restored
            unavailable = invalid
            root = directory
            for (id, name) in owners {
                ownerByTab[id] = name
                tabsBySession[name, default: []].insert(id)
            }
        }
        if persistent.isEmpty {
            try prune(existingTabIDs: Set(document.tabs.map(\.id.rawValue)))
            return
        }
        for pair in persistent.values where !unavailable.contains(pair.name) {
            let spaces = document.spaces.filter { $0.profileID == pair.profileID }
            guard spaces.count == 1, spaces[0].id == pair.spaceID, spaces[0].name == pair.name,
                  document.profiles.contains(where: { $0.id == pair.profileID && $0.name == pair.name }) else {
                unavailable.insert(pair.name)
                continue
            }
        }
        let standalone = Set(document.windows.filter { $0.standalone != nil }.map(\.id))
        var live = Set<UUID>()
        var moved = Set<UUID>()
        for tab in document.tabs {
            let id = tab.id.rawValue
            live.insert(id)
            if let owner = ownerByTab[id], let pair = persistent[owner],
               unavailable.contains(owner) || pair.spaceID != tab.spaceID || standalone.contains(tab.windowID) {
                moved.insert(id)
            }
        }
        try prune(existingTabIDs: live.subtracting(moved))
    }

    func requireAvailable(_ session: String) throws {
        guard !unavailable.contains(session) else {
            throw CLIControlErrorBody(.invalidRequest, "This session’s Space or profile changed. Close the session to forget it.")
        }
    }

    /// 1 to 64 ASCII letters, digits, `.`, `_` or `-`.
    static func validate(_ name: String) throws -> String {
        let allowed = name.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2E || byte == 0x5F || byte == 0x2D
        }
        guard !name.isEmpty, name.utf8.count <= maximumNameLength, allowed else {
            throw CLIControlErrorBody(.invalidParams,
                "Session names are 1 to \(maximumNameLength) characters among A-Z, a-z, 0-9, '.', '_' and '-'.")
        }
        return name
    }

    static func claimedError(tabID: UUID, owner: String) -> CLIControlErrorBody {
        CLIControlErrorBody(code: tabClaimedCode,
            message: "Tab \(tabID.uuidString) is claimed by session \(owner); pass force to take it over.")
    }

    /// Claims `tabID` for `session`. A tab claimed by another session is taken over only with `force`.
    func claim(tabID: UUID, session: String, force: Bool) throws {
        let session = try Self.validate(session)
        try requireAvailable(session)
        let previous = ownerByTab[tabID]
        if let previous {
            if previous == session { return }
            guard force else { throw Self.claimedError(tabID: tabID, owner: previous) }
        }
        if persistent[session] != nil || previous.map({ persistent[$0] != nil }) == true {
            var claims = tabsBySession
            if let previous { claims[previous]?.remove(tabID) }
            claims[session, default: []].insert(tabID)
            try save(persistent, claims: claims)
        }
        if let previous { remove(tabID, from: previous) }
        ownerByTab[tabID] = session
        tabsBySession[session, default: []].insert(tabID)
    }

    /// Releases the claim on `tabID` when it is unclaimed, owned by `session`, or `session` is nil.
    /// Returns false, changing nothing, when another session owns the tab.
    @discardableResult
    func release(tabID: UUID, session: String?) throws -> Bool {
        guard let owner = ownerByTab[tabID] else { return true }
        if let session, session != owner { return false }
        if persistent[owner] != nil {
            var claims = tabsBySession
            claims[owner]?.remove(tabID)
            try save(persistent, claims: claims)
        }
        ownerByTab[tabID] = nil
        remove(tabID, from: owner)
        return true
    }

    func owner(of tabID: UUID) -> String? { ownerByTab[tabID] }

    func claimedTabs(for session: String) -> [UUID] {
        (tabsBySession[session] ?? []).sorted { $0.uuidString < $1.uuidString }
    }

    /// Sessions holding at least one claim, by name.
    func listSessions() -> [(name: String, tabIDs: [UUID])] {
        tabsBySession.keys.sorted().map { ($0, claimedTabs(for: $0)) }
    }

    /// Forgets a session and every claim it holds.
    func removeSession(_ session: String) throws {
        if persistent[session] != nil {
            var proposed = persistent
            proposed[session] = nil
            try save(proposed, claims: tabsBySession)
            persistent = proposed
            unavailable.remove(session)
        }
        for tabID in tabsBySession[session] ?? [] { ownerByTab[tabID] = nil }
        tabsBySession[session] = nil
    }

    /// Drops claims on tabs that no longer exist, such as tabs the user closed.
    func prune(existingTabIDs: Set<UUID>) throws {
        let gone = ownerByTab.filter { !existingTabIDs.contains($0.key) }
        if gone.values.contains(where: { persistent[$0] != nil }) {
            var claims = tabsBySession
            for (id, owner) in gone { claims[owner]?.remove(id) }
            try save(persistent, claims: claims)
        }
        for (id, owner) in gone {
            ownerByTab[id] = nil
            remove(id, from: owner)
        }
    }

    private func remove(_ tabID: UUID, from session: String) {
        tabsBySession[session]?.remove(tabID)
        if tabsBySession[session]?.isEmpty == true { tabsBySession[session] = nil }
    }
}
