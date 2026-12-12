import AppKit
import BrowserCore
import Darwin
import Foundation
import SwiftUI

enum CLIControlInstallerError: Error, Equatable {
    /// Synthetic test bundles never write outside their data root.
    case syntheticBuild
    /// This build carries no executable `circa` beside the browser.
    case binaryMissing
    /// A regular file (or folder) already sits at the link path; it is never overwritten.
    case existingRegularFile
    /// The link path holds a symlink to another program; removal leaves it alone.
    case foreignItem
    case system(Int32)
}

/// Installs the bundled `circa` command as a symlink in `~/.local/bin`. Only symlinks are ever
/// written or removed, and only symlinks to this bundle's `circa` are removed.
struct CLIControlCommandInstaller {
    enum Status: Equatable, Sendable {
        case syntheticDisabled
        case binaryMissing
        case notInstalled
        case installed(onPath: Bool)
        /// `existingTarget` is the foreign symlink's destination, or nil for a non-symlink item.
        case conflict(existingTarget: String?)
    }

    static let commandName = "circa"

    let bundledCLIURL: URL?
    let installDirectory: URL
    let pathEnvironment: String?
    let isSynthetic: Bool

    init(bundledCLIURL: URL? = Self.defaultBundledCLIURL,
         installDirectory: URL = Self.defaultInstallDirectory,
         pathEnvironment: String? = ProcessInfo.processInfo.environment["PATH"],
         isSynthetic: Bool = activeSyntheticDataGuard() != nil) {
        self.bundledCLIURL = bundledCLIURL
        self.installDirectory = installDirectory
        self.pathEnvironment = pathEnvironment
        self.isSynthetic = isSynthetic
    }

    /// `Contents/MacOS/circa`, beside the browser executable.
    static var defaultBundledCLIURL: URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(commandName, isDirectory: false)
    }

    static var defaultInstallDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local", isDirectory: true).appendingPathComponent("bin", isDirectory: true)
    }

    var linkURL: URL { installDirectory.appendingPathComponent(Self.commandName, isDirectory: false) }

    func status() -> Status {
        if isSynthetic { return .syntheticDisabled }
        guard let binary = executableBinary else { return .binaryMissing }
        switch linkState() {
        case .absent: return .notInstalled
        case .other: return .conflict(existingTarget: nil)
        case .symlink(let target):
            guard Self.resolved(target, relativeTo: installDirectory) == Self.resolved(binary) else {
                return .conflict(existingTarget: target)
            }
            return .installed(onPath: isInstallDirectory(onPath: pathEnvironment))
        }
    }

    /// `status()`, but a link missing from the app's own `PATH` is checked against the login shell's.
    /// When the shell cannot answer, no problem is reported.
    func terminalStatus(shell: CLIControlShellPath = .user) async -> Status {
        let status = status()
        guard status == .installed(onPath: false) else { return status }
        guard let path = await shell.searchPath() else { return .installed(onPath: true) }
        return .installed(onPath: isInstallDirectory(onPath: path))
    }

    @discardableResult
    func install() throws -> Status {
        if isSynthetic { throw CLIControlInstallerError.syntheticBuild }
        guard let binary = executableBinary else { throw CLIControlInstallerError.binaryMissing }
        if case .other = linkState() { throw CLIControlInstallerError.existingRegularFile }
        try createInstallDirectory()
        // A temporary link renamed over the destination replaces any previous link atomically.
        let temporary = installDirectory.appendingPathComponent(".\(Self.commandName).\(UUID().uuidString)", isDirectory: false)
        guard symlink(binary.path, temporary.path) == 0 else { throw CLIControlInstallerError.system(errno) }
        // Re-check right before the swap so a regular file that appeared meanwhile is kept.
        if case .other = linkState() {
            unlink(temporary.path)
            throw CLIControlInstallerError.existingRegularFile
        }
        guard rename(temporary.path, linkURL.path) == 0 else {
            let code = errno
            unlink(temporary.path)
            throw CLIControlInstallerError.system(code)
        }
        return status()
    }

    @discardableResult
    func uninstall() throws -> Status {
        if isSynthetic { throw CLIControlInstallerError.syntheticBuild }
        switch status() {
        case .installed:
            guard unlink(linkURL.path) == 0 else { throw CLIControlInstallerError.system(errno) }
        case .conflict:
            throw CLIControlInstallerError.foreignItem
        case .notInstalled, .binaryMissing, .syntheticDisabled:
            break
        }
        return status()
    }

    // MARK: Inspection

    private enum LinkState { case absent, symlink(String), other }

    private var executableBinary: URL? {
        guard let bundledCLIURL, FileManager.default.isExecutableFile(atPath: bundledCLIURL.path) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: bundledCLIURL.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        return bundledCLIURL
    }

    private func linkState() -> LinkState {
        var info = stat()
        guard lstat(linkURL.path, &info) == 0 else { return .absent }
        guard info.st_mode & S_IFMT == S_IFLNK else { return .other }
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path) else { return .other }
        return .symlink(target)
    }

    private func createInstallDirectory() throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: installDirectory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { throw CLIControlInstallerError.system(ENOTDIR) }
            return
        }
        do {
            try FileManager.default.createDirectory(at: installDirectory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o755])
        } catch {
            throw CLIControlInstallerError.system(EIO)
        }
    }

    private func isInstallDirectory(onPath pathEnvironment: String?) -> Bool {
        guard let pathEnvironment else { return false }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let wanted = Self.resolved(installDirectory.path)
        return pathEnvironment.split(separator: ":").contains { component in
            var entry = String(component)
            if entry == "~" { entry = home } else if entry.hasPrefix("~/") { entry = home + entry.dropFirst(1) }
            guard entry.hasPrefix("/") else { return false }
            return Self.resolved(entry) == wanted
        }
    }

    private static func resolved(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
    private static func resolved(_ path: String) -> String { resolved(URL(fileURLWithPath: path)) }
    private static func resolved(_ target: String, relativeTo directory: URL) -> String {
        resolved(target.hasPrefix("/") ? URL(fileURLWithPath: target) : directory.appendingPathComponent(target))
    }
}

/// The Settings › Advanced row that installs or removes the `circa` command link.
@MainActor
struct BrowserCLICommandSettingsRow: View {
    var installer = CLIControlCommandInstaller()
    @State private var status: CLIControlCommandInstaller.Status = .notInstalled
    @State private var failure: String?
    @State private var copied = false
    private let shell = CLIControlShellPath.user

    var body: some View {
        HStack(spacing: 12) {
            SettingsRowLabel(title: uiText("circa command in Terminal"), subtitle: failure ?? Self.caption(for: status))
                .accessibilityIdentifier("settings-circa-command-status")
            Spacer(minLength: 8)
            if status == .installed(onPath: false), let fix = shell.fixCommand {
                Button(copied ? uiText("Copied") : uiText("Copy Fix")) { copy(fix) }
                    .controlSize(.small)
                    .help(fix)
                    .accessibilityIdentifier("settings-circa-command-copy-fix")
            }
            if let action = Self.actionTitle(for: status) {
                Button(action) { run() }
                    .controlSize(.small)
                    .accessibilityIdentifier("settings-circa-command-action")
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 9).frame(minHeight: 38)
        .task { await refresh() }
        // Coming back from Terminal after applying the fix clears the warning.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard status == .installed(onPath: false) else { return }
            Task { await refresh() }
        }
    }

    private func refresh() async {
        let immediate = installer.status()
        // The link itself shows at once; the warning waits for the shell's answer.
        if immediate != .installed(onPath: false) { status = immediate }
        else if status != immediate { status = .installed(onPath: true) }
        let checked = await installer.terminalStatus(shell: shell)
        // The link may have been installed or removed while the shell was starting.
        guard installer.status() == immediate else { return }
        status = checked
        if checked != .installed(onPath: false) { copied = false }
    }

    private func copy(_ command: String) {
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(command, forType: .string)
    }

    private func run() {
        do {
            if case .installed = status { try installer.uninstall() } else { try installer.install() }
            failure = nil
            Task { await refresh() }
        } catch {
            status = installer.status()
            failure = Self.message(for: error)
        }
    }

    static func caption(for status: CLIControlCommandInstaller.Status) -> String {
        switch status {
        case .syntheticDisabled: uiText("Not available in test builds.")
        case .binaryMissing: uiText("Not available in this build.")
        case .notInstalled: uiText("Adds a link at ~/.local/bin/circa so you can run circa from Terminal.")
        case .installed(onPath: true): uiText("Installed at ~/.local/bin/circa.")
        case .installed(onPath: false): CLIControlShellPath.user.fixCommand == nil
            ? uiText("Installed, but your shell does not look in ~/.local/bin. Add that folder to its PATH.")
            : uiText("Installed, but Terminal does not look in ~/.local/bin yet. Copy the fix, run it in Terminal, then open a new window.")
        case .conflict(existingTarget: .some): uiText("~/.local/bin/circa links to another program. Reinstalling replaces that link.")
        case .conflict(existingTarget: nil): uiText("Another file already exists at ~/.local/bin/circa. Remove it to install the command.")
        }
    }

    static func actionTitle(for status: CLIControlCommandInstaller.Status) -> String? {
        switch status {
        case .syntheticDisabled, .binaryMissing, .conflict(existingTarget: nil): nil
        case .notInstalled: uiText("Install circa Command")
        case .installed: uiText("Remove circa Command")
        case .conflict(existingTarget: .some): uiText("Reinstall circa Command")
        }
    }

    static func message(for error: Error) -> String {
        switch error as? CLIControlInstallerError {
        case .existingRegularFile: uiText("Another file already exists at ~/.local/bin/circa. Remove it to install the command.")
        case .foreignItem: uiText("~/.local/bin/circa links to another program. Reinstalling replaces that link.")
        case .syntheticBuild: uiText("Not available in test builds.")
        case .binaryMissing: uiText("Not available in this build.")
        case .system, nil: uiText("The circa command could not be updated in ~/.local/bin.")
        }
    }
}
