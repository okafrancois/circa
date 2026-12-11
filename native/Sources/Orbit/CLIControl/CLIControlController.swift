import AppKit
import BrowserCore
import Combine
import Darwin
import Foundation
import os

enum CLIControlDoorbellDecision: Equatable, Sendable {
    case allowOnce, allowForSession, deny
}

/// Runs the command-line control while the user allows it: owns the socket server, the router
/// and the peers approved for this session.
@MainActor
final class CLIControlController {
    /// Synthetic test bundles only: serve control without changing the saved setting.
    static let syntheticLaunchArgument = "--orbit-enable-cli-control"

    let locator: CLIControlSocketLocator
    let router: CLIControlRouter
    let appVersion: String
    let bundleID: String
    /// Set only for synthetic runs that passed `syntheticLaunchArgument`.
    let forceEnabled: Bool
    /// Asks the user about a peer; replaced in tests.
    var askUser: (CLIControlPeerIdentity, Bool) async -> CLIControlDoorbellDecision = { peer, allowOnceOnly in
        await CLIControlDoorbell.ask(peer: peer, allowOnceOnly: allowOnceOnly)
    }
    var serverSigning: (teamIdentifier: String?, cdHashHex: String?) = CLIControlPeerAuthenticator.currentProcessSigning()

    private(set) var server: CLIControlSocketServer?
    private(set) var sessionApprovedKeys: Set<String> = []
    private(set) var lastStartError: (any Error)?
    private var observation: AnyCancellable?
    private var isSettingEnabled = false
    private var prompts: Task<Void, Never>?
    private static let log = Logger(subsystem: "local.orbit", category: "cli-control")

    init(app: OrbitApplication?, locator: CLIControlSocketLocator, appVersion: String, bundleID: String, forceEnabled: Bool = false) {
        self.locator = locator
        self.appVersion = appVersion
        self.bundleID = bundleID
        self.forceEnabled = forceEnabled
        router = CLIControlRouter(app: app, appVersion: appVersion, bundleID: bundleID)
        router.socketPath = { [locator] in locator.socketURL.path }
    }

    var isRunning: Bool { server?.isRunning == true }

    /// Follows `allowCommandLineControl`: the server starts when it turns on and stops, closing
    /// every connection and removing the socket, when it turns off. No restart is needed.
    func observe(_ settings: BrowserSettingsRuntime) {
        observation = settings.$document
            .map(\.allowCommandLineControl)
            .removeDuplicates()
            .sink { [weak self] enabled in
                MainActor.assumeIsolated { self?.settingChanged(enabled) }
            }
        settingChanged(settings.document.allowCommandLineControl)
    }

    func settingChanged(_ enabled: Bool) {
        isSettingEnabled = enabled
        apply(enabled || forceEnabled)
    }

    private func apply(_ enabled: Bool) {
        if enabled { start() } else { stop() }
    }

    func start() {
        guard server == nil else { return }
        let configuration = CLIControlSocketServer.Configuration(locator: locator, appVersion: appVersion, bundleID: bundleID)
        let server = CLIControlSocketServer(configuration: configuration,
            authorize: { [weak self] peer in await self?.authorize(peer) ?? false },
            handle: { [weak router] request in
                guard let router else { return .failure(id: request.id, .controlDisabled, "Command-line control is off.") }
                return await router.handle(request)
            })
        do {
            try server.start()
            self.server = server
            lastStartError = nil
        } catch {
            lastStartError = error
            Self.log.error("CLI control could not start: \(String(describing: error), privacy: .public)")
        }
    }

    /// Closes the listener and every connection, removes the socket and metadata, and forgets
    /// session approvals.
    func stop() {
        if let server {
            server.stop()
            self.server = nil
        } else {
            CLIControlSocketServer.cleanupStaleFiles(locator: locator)
        }
        sessionApprovedKeys.removeAll()
    }

    func detach() {
        observation = nil
        stop()
    }

    /// Admits a peer: automatically when policy allows, otherwise after asking the user. Prompts
    /// are shown one at a time; control turned off meanwhile refuses the peer.
    func authorize(_ peer: CLIControlPeerIdentity) async -> Bool {
        guard server != nil else { return false }
        let team = serverSigning.teamIdentifier
        let verdict = CLIControlPeerAuthenticator.evaluate(peer: peer, serverUID: geteuid(), serverTeamID: team,
            serverCDHashHex: serverSigning.cdHashHex, allowSameUIDWithoutTeam: (team ?? "").isEmpty,
            approvedKeys: sessionApprovedKeys)
        switch verdict {
        case .allowAutomatic: return true
        case .deny(let reason):
            Self.log.notice("CLI control refused a peer: \(reason, privacy: .public)")
            return false
        case .prompt(let allowOnceOnly):
            let previous = prompts
            let decision = Task { @MainActor [weak self] () -> CLIControlDoorbellDecision in
                await previous?.value
                guard let self, server != nil else { return .deny }
                // An earlier prompt may already have approved this program for the session.
                if !allowOnceOnly, let key = CLIControlPeerAuthenticator.approvalKey(for: peer), sessionApprovedKeys.contains(key) {
                    return .allowOnce
                }
                return await askUser(peer, allowOnceOnly)
            }
            prompts = Task { _ = await decision.value }
            let answer = await decision.value
            guard server != nil else { return false }
            switch answer {
            case .deny: return false
            case .allowOnce: return true
            case .allowForSession:
                if !allowOnceOnly, let key = CLIControlPeerAuthenticator.approvalKey(for: peer) { sessionApprovedKeys.insert(key) }
                return true
            }
        }
    }
}

/// The prompt shown when an unknown local program connects.
@MainActor
enum CLIControlDoorbell {
    static func ask(peer: CLIControlPeerIdentity, allowOnceOnly: Bool, timeout: TimeInterval = 60) async -> CLIControlDoorbellDecision {
        let alert = OrbitFloatingMaterial.alert()
        alert.alertStyle = .warning
        alert.messageText = uiFormat("Allow “%@” to Control Circa?", peer.displayName)
        let program = peer.executablePath ?? uiText("Unknown program")
        var informative = uiFormat("This program wants to read and control your open tabs from the command line. Private windows are never exposed.\n\nProgram: %@\nSignature: %@",
                                   program, signature(of: peer))
        if allowOnceOnly {
            informative += "\n\n" + uiText("Shells and interpreters can only be allowed once, because they can run any script.")
        }
        alert.informativeText = informative
        // Return denies: a stray key press must never grant control.
        let deny = alert.addButton(withTitle: uiText("Deny"))
        deny.keyEquivalent = "\r"
        if !allowOnceOnly {
            alert.addButton(withTitle: uiText("Allow for Session")).keyEquivalent = ""
        }
        alert.addButton(withTitle: uiText("Allow Once")).keyEquivalent = ""
        let timer = Timer(timeInterval: timeout, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.abortModal() }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        NSApp.activate()
        let response = alert.runModal()
        timer.invalidate()
        switch response {
        case .alertSecondButtonReturn: return allowOnceOnly ? .allowOnce : .allowForSession
        case .alertThirdButtonReturn: return allowOnceOnly ? .deny : .allowOnce
        default: return .deny
        }
    }

    static func signature(of peer: CLIControlPeerIdentity) -> String {
        guard let identifier = peer.signingIdentifier else { return uiText("No valid signature") }
        guard let team = peer.teamIdentifier, !team.isEmpty else { return identifier }
        return identifier + " (" + team + ")"
    }
}

// MARK: - Application wiring

extension OrbitApplication {
    /// Prepares command-line control once the environment exists. Nothing listens until the user
    /// turns the setting on (or a synthetic run passes `--orbit-enable-cli-control`).
    func configureCLIControl() {
        guard cliControl == nil, let environment, let dataRoot = cliControlDataRoot(environment) else { return }
        let synthetic = activeSyntheticDataGuard() != nil
        let forced = synthetic && ProcessInfo.processInfo.arguments.contains(CLIControlController.syntheticLaunchArgument)
        let info = Bundle.main.infoDictionary ?? [:]
        let controller = CLIControlController(app: self, locator: CLIControlSocketLocator(dataRoot: dataRoot),
            appVersion: info["CFBundleShortVersionString"] as? String ?? "0",
            bundleID: Bundle.main.bundleIdentifier ?? "", forceEnabled: forced)
        cliControl = controller
        controller.observe(environment.settings)
    }

    /// The product data root, or the folder of the session file for builds without one. A
    /// temporary session has no stable place for a socket, so it never serves control.
    private func cliControlDataRoot(_ environment: OrbitEnvironment) -> URL? {
        if let root = activeSiteSessionConfiguration()?.dataRoot { return root }
        return environment.sessionFile?.deletingLastPathComponent()
    }

    func stopCLIControl() {
        cliControl?.detach()
        cliControl = nil
    }
}
