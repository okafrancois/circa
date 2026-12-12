import Darwin
import Foundation

/// The user's login shell, asked for the `PATH` a Terminal window gets. An app opened from the
/// Dock inherits only the system `PATH`, so its own environment says nothing about Terminal.
struct CLIControlShellPath: Sendable {
    let shell: String
    var timeout: TimeInterval = 5

    static var user: CLIControlShellPath {
        let entry = getpwuid(getuid())?.pointee.pw_shell.map { String(cString: $0) }
        return CLIControlShellPath(shell: entry.flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh")
    }

    /// Nil when the shell cannot be asked: it is missing, fails, or is still starting at the timeout.
    func searchPath() async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: read()) }
        }
    }

    /// The Terminal line that adds `~/.local/bin` to `PATH` for this shell, or nil for an unknown shell.
    var fixCommand: String? {
        let line = #"export PATH="$HOME/.local/bin:$PATH""#
        switch (shell as NSString).lastPathComponent {
        case "zsh": return "echo '\(line)' >> ~/.zshrc"
        case "bash": return "echo '\(line)' >> ~/.bash_profile"
        case "fish": return "fish_add_path ~/.local/bin"
        default: return nil
        }
    }

    private static let marker = "__circa_path__"

    private func read() -> String? {
        // A file rather than a pipe: a background program started by the profile may keep a pipe open.
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("circa-path-\(UUID().uuidString)", isDirectory: false)
        guard FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forWritingTo: output) else { return nil }
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: output)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-i", "-c", "echo \(Self.marker); /usr/bin/printenv PATH"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        guard (try? process.run()) != nil else { return nil }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            return nil
        }
        guard let data = try? Data(contentsOf: output) else { return nil }
        // Profiles may print a greeting first; only the line after the last marker counts.
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        guard let index = lines.lastIndex(where: { $0.hasSuffix(Self.marker) }), index + 1 < lines.count,
              !lines[index + 1].isEmpty else { return nil }
        return String(lines[index + 1])
    }
}
