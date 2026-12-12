import Darwin
import Foundation
import Testing
@testable import Orbit

/// Every case runs in a private temporary folder; the real `~/.local/bin` is never touched.
@Suite("CLIControlCommandInstallerTests")
struct CLIControlCommandInstallerTests {
    private final class Sandbox {
        let root: URL
        let binary: URL
        let bin: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("circa-installer-\(UUID().uuidString)", isDirectory: true)
            let app = root.appendingPathComponent("Circa.app/Contents/MacOS", isDirectory: true)
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            binary = app.appendingPathComponent("circa")
            try Data("#!/bin/sh\n".utf8).write(to: binary)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
            bin = root.appendingPathComponent("home/.local/bin", isDirectory: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }
        var link: URL { bin.appendingPathComponent("circa") }
        func installer(path: String? = nil, synthetic: Bool = false, binary: URL? = nil) -> CLIControlCommandInstaller {
            CLIControlCommandInstaller(bundledCLIURL: binary ?? self.binary, installDirectory: bin,
                                       pathEnvironment: path ?? "/usr/bin:\(bin.path)", isSynthetic: synthetic)
        }
    }

    @Test("A missing link reports notInstalled; install creates the folder and the link")
    func installRoundTrip() throws {
        let box = try Sandbox()
        let installer = box.installer()
        #expect(installer.status() == .notInstalled)
        #expect(try installer.install() == .installed(onPath: true))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: box.link.path) == box.binary.path)
        let mode = try FileManager.default.attributesOfItem(atPath: box.bin.path)[.posixPermissions] as? Int
        #expect(mode == 0o755)
        // Reinstalling over our own link is idempotent.
        #expect(try installer.install() == .installed(onPath: true))
        #expect(try installer.uninstall() == .notInstalled)
        #expect(!FileManager.default.fileExists(atPath: box.link.path))
        #expect(try installer.uninstall() == .notInstalled)
    }

    @Test("An install directory missing from PATH is reported")
    func notOnPath() throws {
        let box = try Sandbox()
        let installer = box.installer(path: "/usr/bin:/bin")
        #expect(try installer.install() == .installed(onPath: false))
        #expect(box.installer(path: "").status() == .installed(onPath: false))
    }

    /// A stand-in login shell that prints a greeting, then runs the request with its own PATH.
    private func shell(_ box: Sandbox, path: String, timeout: TimeInterval = 5, before: String = "echo hello") throws -> CLIControlShellPath {
        let url = box.root.appendingPathComponent("zsh")
        try Data("#!/bin/sh\n\(before)\nPATH='\(path)'; export PATH\neval \"$4\"\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return CLIControlShellPath(shell: url.path, timeout: timeout)
    }

    @Test("The login shell's PATH decides the warning, not the app's")
    func shellPathDecides() async throws {
        let box = try Sandbox()
        let installer = box.installer(path: "/usr/bin:/bin")
        try installer.install()
        let present = try shell(box, path: "/usr/bin:\(box.bin.path)")
        #expect(await installer.terminalStatus(shell: present) == .installed(onPath: true))
        let absent = try shell(box, path: "/usr/bin:/bin")
        #expect(await installer.terminalStatus(shell: absent) == .installed(onPath: false))
    }

    @Test("A shell that is missing or never answers raises no warning")
    func shellUnavailable() async throws {
        let box = try Sandbox()
        let installer = box.installer(path: "/usr/bin:/bin")
        try installer.install()
        #expect(await installer.terminalStatus(shell: CLIControlShellPath(shell: "/nonexistent/zsh")) == .installed(onPath: true))
        let stuck = try shell(box, path: "/usr/bin", timeout: 0.3, before: "exec sleep 20")
        let start = Date()
        #expect(await installer.terminalStatus(shell: stuck) == .installed(onPath: true))
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test("The fix matches the shell and is absent for an unknown one")
    func shellFix() {
        #expect(CLIControlShellPath(shell: "/bin/zsh").fixCommand?.hasSuffix(">> ~/.zshrc") == true)
        #expect(CLIControlShellPath(shell: "/bin/bash").fixCommand?.hasSuffix(">> ~/.bash_profile") == true)
        #expect(CLIControlShellPath(shell: "/opt/homebrew/bin/fish").fixCommand == "fish_add_path ~/.local/bin")
        #expect(CLIControlShellPath(shell: "/bin/tcsh").fixCommand == nil)
    }

    @Test("A regular file at the link path is a conflict and is never overwritten or removed")
    func regularFileConflict() throws {
        let box = try Sandbox()
        try FileManager.default.createDirectory(at: box.bin, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: box.link)
        let installer = box.installer()
        #expect(installer.status() == .conflict(existingTarget: nil))
        #expect(throws: CLIControlInstallerError.existingRegularFile) { try installer.install() }
        #expect(throws: CLIControlInstallerError.foreignItem) { try installer.uninstall() }
        #expect(try Data(contentsOf: box.link) == Data("mine".utf8))
    }

    @Test("A foreign symlink is a conflict: uninstall keeps it, install replaces it")
    func foreignSymlinkConflict() throws {
        let box = try Sandbox()
        try FileManager.default.createDirectory(at: box.bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: box.link.path, withDestinationPath: "/usr/bin/true")
        let installer = box.installer()
        #expect(installer.status() == .conflict(existingTarget: "/usr/bin/true"))
        #expect(throws: CLIControlInstallerError.foreignItem) { try installer.uninstall() }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: box.link.path) == "/usr/bin/true")
        #expect(try installer.install() == .installed(onPath: true))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: box.link.path) == box.binary.path)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: box.bin.path)
        #expect(leftovers == ["circa"])
    }

    @Test("Synthetic builds refuse to install or remove and never create the folder")
    func syntheticDisabled() throws {
        let box = try Sandbox()
        let installer = box.installer(synthetic: true)
        #expect(installer.status() == .syntheticDisabled)
        #expect(throws: CLIControlInstallerError.syntheticBuild) { try installer.install() }
        #expect(throws: CLIControlInstallerError.syntheticBuild) { try installer.uninstall() }
        #expect(!FileManager.default.fileExists(atPath: box.bin.path))
    }

    @Test("Without an executable bundled circa nothing can be installed")
    func binaryMissing() throws {
        let box = try Sandbox()
        let missing = box.installer(binary: box.root.appendingPathComponent("nope"))
        #expect(missing.status() == .binaryMissing)
        #expect(throws: CLIControlInstallerError.binaryMissing) { try missing.install() }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: box.binary.path)
        #expect(box.installer().status() == .binaryMissing)
        #expect(!FileManager.default.fileExists(atPath: box.bin.path))
    }

    @Test("Each status maps to localized copy and the expected action")
    @MainActor func rowCopy() {
        #expect(BrowserCLICommandSettingsRow.actionTitle(for: .syntheticDisabled) == nil)
        #expect(BrowserCLICommandSettingsRow.actionTitle(for: .conflict(existingTarget: nil)) == nil)
        #expect(BrowserCLICommandSettingsRow.actionTitle(for: .notInstalled) != nil)
        #expect(BrowserCLICommandSettingsRow.actionTitle(for: .installed(onPath: false)) != nil)
        #expect(BrowserCLICommandSettingsRow.actionTitle(for: .conflict(existingTarget: "/x")) != nil)
        #expect(BrowserCLICommandSettingsRow.caption(for: .installed(onPath: true))
            != BrowserCLICommandSettingsRow.caption(for: .installed(onPath: false)))
    }
}
