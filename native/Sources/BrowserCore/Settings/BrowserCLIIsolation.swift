import Foundation

/// A capability minted only while creating a fresh pair of identities. No inference
/// from names, timestamps, order or previously existing profiles.
public struct BrowserCLIIsolation: Codable, Equatable, Sendable {
    public let spaceID: SpaceID
    public let profileID: ProfileID
    public let name: String
    public private(set) var removalStarted = false

    fileprivate init(name: String) {
        spaceID = SpaceID()
        profileID = ProfileID()
        self.name = name
    }

    fileprivate static func directory(in root: URL) -> URL {
        // Foundation standardizes /private/tmp and /private/var to their system
        // aliases. Expand only these aliases before the no-follow store walk.
        let directory = root.path.hasPrefix("/tmp/") || root.path.hasPrefix("/var/")
            ? URL(fileURLWithPath: "/private" + root.path, isDirectory: true) : root
        return directory.appendingPathComponent("CLIIsolations", isDirectory: true)
    }

    private static func file(_ id: SpaceID, root: URL) -> URL {
        directory(in: root).appendingPathComponent(id.rawValue.uuidString + ".json")
    }

    fileprivate func record(in root: URL) throws {
        try BrowserPermissionFile.save(JSONEncoder().encode(self), to: Self.file(spaceID, root: root))
    }

    public static func load(_ id: SpaceID, root: URL) throws -> Self? {
        guard let data = try BrowserPermissionFile.load(file(id, root: root), maximumBytes: 4096) else { return nil }
        let value = try JSONDecoder().decode(Self.self, from: data)
        return value.spaceID == id ? value : nil
    }

    public func markRemoval(in root: URL) throws {
        var pending = self
        pending.removalStarted = true
        try pending.record(in: root)
    }

    public func forget(in root: URL) throws {
        try BrowserPermissionFile.remove(Self.file(spaceID, root: root))
    }
}

/// Only opt-in isolated sessions are persisted. They carry no page content, URLs,
/// cookies, access grants or credentials. Restoring a claim requires the original
/// isolation record and a matching tab in the current browser session.
public struct BrowserCLISession: Codable, Equatable, Sendable {
    public let isolation: BrowserCLIIsolation
    public let tabIDs: Set<UUID>

    public init(isolation: BrowserCLIIsolation, tabIDs: Set<UUID>) {
        self.isolation = isolation
        self.tabIDs = tabIDs
    }

    private struct Document: Codable {
        let version: Int
        let sessions: [BrowserCLISession]
    }

    private static func file(in root: URL) -> URL {
        BrowserCLIIsolation.directory(in: root).appendingPathComponent("sessions.json")
    }

    public static func load(in root: URL) throws -> [Self] {
        guard let data = try BrowserPermissionFile.load(file(in: root), maximumBytes: 1_048_576) else { return [] }
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard document.version == 1 else { throw BrowserPermissionFile.Failure.unsafeFile }
        return document.sessions
    }

    public static func save(_ sessions: [Self], in root: URL) throws {
        if sessions.isEmpty { try BrowserPermissionFile.remove(file(in: root)); return }
        let payload = try JSONEncoder().encode(Document(version: 1, sessions: sessions))
        try BrowserPermissionFile.save(payload, to: file(in: root), maximumBytes: 1_048_576, fullSync: false)
    }
}

public extension BrowserStore {
    /// Publish once, after both identities and their ownership record exist.
    func createCLIIsolation(name: String, root: URL) throws -> BrowserCLIIsolation {
        try Task.checkCancellation()
        let name = try Self.validatedSpaceName(name)
        guard name.count <= 64, name.utf8.count <= 256,
              !spaces.values.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
              !profiles.values.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw BrowserStoreError.invalidSpaceName
        }
        let pair = BrowserCLIIsolation(name: name)
        try pair.record(in: root)
        profiles[pair.profileID] = BrowserProfile(id: pair.profileID, name: name)
        profileOrder.append(pair.profileID)
        spaces[pair.spaceID] = BrowserSpace(id: pair.spaceID, profileID: pair.profileID, name: name)
        spaceOrder.append(pair.spaceID)
        publishOrganizationChange()
        return pair
    }

    /// Check inside the same actor turn that removes the Space, after outstanding
    /// adoptions settle. Never discard open tabs, a shared profile or a renamed pair.
    func validateCLIIsolation(_ pair: BrowserCLIIsolation) throws {
        try Task.checkCancellation()
        let id = pair.spaceID, profile = pair.profileID
        guard profile != profileOrder.first, profiles[profile]?.name == pair.name,
              spaces[id]?.name == pair.name, spaces[id]?.profileID == profile,
              !spaces.values.contains(where: { $0.profileID == profile && $0.id != id }),
              !windows.values.contains(where: { $0.standaloneProfileID == profile }),
              !tabs.values.contains(where: { $0.spaceID == id }),
              organization.pinned[id, default: []].isEmpty, organization.today[id, default: []].isEmpty,
              organization.favorites[profile, default: []].isEmpty else { throw BrowserSettingsError.spaceNotEmpty }
    }
}
