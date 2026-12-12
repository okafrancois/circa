import BrowserCore
import Foundation

/// Named command-line sessions and the tabs they claim.
///
/// A claim is advisory between cooperating callers: a caller that names its session cannot
/// change or close another session's tabs, and `sessions.close` closes only the tabs its session
/// claimed, never unclaimed tabs. Claims live in memory only and disappear when their tab closes.
@MainActor
final class CLIControlSessionRegistry {
    /// Error code returned when a session acts on a tab another session claimed.
    static let tabClaimedCode = "tabClaimed"
    static let maximumNameLength = 64

    private var tabsBySession: [String: Set<UUID>] = [:]
    private var ownerByTab: [UUID: String] = [:]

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
        if let owner = ownerByTab[tabID] {
            if owner == session { return }
            guard force else { throw Self.claimedError(tabID: tabID, owner: owner) }
            remove(tabID, from: owner)
        }
        ownerByTab[tabID] = session
        tabsBySession[session, default: []].insert(tabID)
    }

    /// Releases the claim on `tabID` when it is unclaimed, owned by `session`, or `session` is nil.
    /// Returns false, changing nothing, when another session owns the tab.
    @discardableResult
    func release(tabID: UUID, session: String?) -> Bool {
        guard let owner = ownerByTab[tabID] else { return true }
        if let session, session != owner { return false }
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
    func removeSession(_ session: String) {
        for tabID in tabsBySession[session] ?? [] { ownerByTab[tabID] = nil }
        tabsBySession[session] = nil
    }

    /// Drops claims on tabs that no longer exist, such as tabs the user closed.
    func prune(existingTabIDs: Set<UUID>) {
        for tabID in ownerByTab.keys where !existingTabIDs.contains(tabID) {
            release(tabID: tabID, session: nil)
        }
    }

    private func remove(_ tabID: UUID, from session: String) {
        tabsBySession[session]?.remove(tabID)
        if tabsBySession[session]?.isEmpty == true { tabsBySession[session] = nil }
    }
}
