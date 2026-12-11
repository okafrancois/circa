import Darwin
import Foundation
import Security

/// Who is on the other end of an accepted control socket connection.
public struct CLIControlPeerIdentity: Sendable, Equatable {
    public var uid: uid_t
    public var pid: pid_t
    public var executablePath: String?
    /// Only set when the peer's code signature is valid.
    public var signingIdentifier: String?
    /// Only set when the peer's code signature is valid.
    public var teamIdentifier: String?
    /// Only set when the peer's code signature is valid.
    public var cdHashHex: String?
    public var hasHardenedRuntime: Bool

    public init(uid: uid_t, pid: pid_t, executablePath: String? = nil, signingIdentifier: String? = nil,
                teamIdentifier: String? = nil, cdHashHex: String? = nil, hasHardenedRuntime: Bool = false) {
        self.uid = uid
        self.pid = pid
        self.executablePath = executablePath
        self.signingIdentifier = signingIdentifier
        self.teamIdentifier = teamIdentifier
        self.cdHashHex = cdHashHex
        self.hasHardenedRuntime = hasHardenedRuntime
    }

    public var displayName: String {
        executablePath.map { ($0 as NSString).lastPathComponent } ?? signingIdentifier ?? "pid \(pid)"
    }
}

public enum CLIControlPeerVerdict: Sendable, Equatable {
    case allowAutomatic
    /// Ask the user. `allowOnceOnly` peers (shells, interpreters, relays) are never remembered.
    case prompt(allowOnceOnly: Bool)
    case deny(reason: String)
}

public enum CLIControlPeerAuthError: Error, Sendable, Equatable {
    case peerCredentials(errno: Int32)
}

public enum CLIControlPeerAuthenticator {
    /// Programs that run arbitrary input or relay connections for someone else.
    public static let delegatingProgramNames: Set<String> = [
        "sh", "bash", "zsh", "fish", "dash", "ksh", "csh", "tcsh", "env",
        "python", "node", "deno", "bun", "ruby", "perl", "php", "lua", "tclsh", "expect",
        "osascript", "swift", "nc", "ncat", "netcat", "socat", "ssh", "curl", "telnet", "lldb", "gdb",
    ]

    /// True for shells, interpreters, debuggers and network relays. Version suffixes such as
    /// `python3.12` or `perl5.34` are ignored.
    public static func actsForOthers(executablePath: String?, signingIdentifier: String?) -> Bool {
        var candidates: [String] = []
        if let path = executablePath, !path.isEmpty { candidates.append((path as NSString).lastPathComponent) }
        if let identifier = signingIdentifier, !identifier.isEmpty {
            candidates.append(identifier)
            if let last = identifier.split(separator: ".").last { candidates.append(String(last)) }
        }
        return candidates.contains { delegatingProgramNames.contains(baseProgramName($0)) }
    }

    static func baseProgramName(_ name: String) -> String {
        let lower = name.lowercased()
        if delegatingProgramNames.contains(lower) { return lower }
        // Drop a trailing version: digits, dots and dashes (python3, python3.12, perl5.34, node-20).
        var trimmed = Substring(lower)
        while let last = trimmed.last, last.isNumber || last == "." || last == "-" { trimmed.removeLast() }
        return String(trimmed)
    }

    /// A stable key for remembering an approval, or nil when the peer has no stable code identity.
    public static func approvalKey(for peer: CLIControlPeerIdentity) -> String? {
        if let team = peer.teamIdentifier, !team.isEmpty, let identifier = peer.signingIdentifier, !identifier.isEmpty {
            return "team:\(team):\(identifier)"
        }
        if let cdHash = peer.cdHashHex, !cdHash.isEmpty { return "cdhash:\(cdHash)" }
        return nil
    }

    public static func evaluate(peer: CLIControlPeerIdentity, serverUID: uid_t, serverTeamID: String?, serverCDHashHex: String?,
                                allowSameUIDWithoutTeam: Bool, approvedKeys: Set<String>) -> CLIControlPeerVerdict {
        guard peer.uid == serverUID else { return .deny(reason: "Peer user ID mismatch") }
        if (serverTeamID ?? "").isEmpty, allowSameUIDWithoutTeam { return .allowAutomatic }
        if let team = serverTeamID, !team.isEmpty, peer.teamIdentifier == team, peer.hasHardenedRuntime { return .allowAutomatic }
        if let cdHash = serverCDHashHex, !cdHash.isEmpty, peer.cdHashHex?.lowercased() == cdHash.lowercased() { return .allowAutomatic }
        let delegating = actsForOthers(executablePath: peer.executablePath, signingIdentifier: peer.signingIdentifier)
        if !delegating, let key = approvalKey(for: peer), approvedKeys.contains(key) { return .allowAutomatic }
        return .prompt(allowOnceOnly: delegating)
    }

    /// Reads the kernel-attested peer of an accepted Unix socket, then its code signature.
    public static func inspect(socket fd: Int32) throws -> CLIControlPeerIdentity {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { throw CLIControlPeerAuthError.peerCredentials(errno: errno) }
        var pid: pid_t = 0
        var pidLength = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidLength) == 0 else {
            throw CLIControlPeerAuthError.peerCredentials(errno: errno)
        }
        var identity = CLIControlPeerIdentity(uid: uid, pid: pid)
        var token = audit_token_t()
        var tokenLength = socklen_t(MemoryLayout<audit_token_t>.size)
        // The audit token pins the exact process instance, so a recycled PID cannot be misattributed.
        let guest: SecCode?
        if getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenLength) == 0 {
            let tokenData = withUnsafeBytes(of: &token) { Data($0) }
            guest = copyGuest(attributes: [kSecGuestAttributeAudit: tokenData])
        } else {
            guest = copyGuest(attributes: [kSecGuestAttributePid: NSNumber(value: pid)])
        }
        if let guest { applySigning(of: guest, to: &identity) }
        if identity.executablePath == nil { identity.executablePath = processPath(pid) }
        return identity
    }

    /// Team ID and cdhash of the running app, used as the server side of `evaluate`.
    public static func currentProcessSigning() -> (teamIdentifier: String?, cdHashHex: String?) {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return (nil, nil) }
        var identity = CLIControlPeerIdentity(uid: geteuid(), pid: getpid())
        applySigning(of: code, to: &identity)
        return (identity.teamIdentifier, identity.cdHashHex)
    }

    private static func copyGuest(attributes: [CFString: Any]) -> SecCode? {
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess else { return nil }
        return code
    }

    private static func applySigning(of code: SecCode, to identity: inout CLIControlPeerIdentity) {
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return }
        var path: CFURL?
        if SecCodeCopyPath(staticCode, [], &path) == errSecSuccess, let url = path as URL? { identity.executablePath = url.path }
        var cfInfo: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &cfInfo) == errSecSuccess,
              let info = cfInfo as? [String: Any] else { return }
        if let main = info[kSecCodeInfoMainExecutable as String] as? URL { identity.executablePath = main.path }
        // Code identity is trusted only when the running code still satisfies its signature.
        guard SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return }
        if let unique = info[kSecCodeInfoUnique as String] as? Data {
            identity.cdHashHex = unique.map { String(format: "%02x", $0) }.joined()
        }
        identity.signingIdentifier = info[kSecCodeInfoIdentifier as String] as? String
        identity.teamIdentifier = info[kSecCodeInfoTeamIdentifier as String] as? String
        if let flags = info[kSecCodeInfoFlags as String] as? UInt32 {
            identity.hasHardenedRuntime = SecCodeSignatureFlags(rawValue: flags).contains(.runtime)
        }
    }

    private static func processPath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let bytes = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
