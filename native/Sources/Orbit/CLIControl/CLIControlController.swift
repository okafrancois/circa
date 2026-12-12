import AppKit
import BrowserCore
import BrowserShell
import Combine
import Darwin
import Foundation
import os

enum CLIControlDoorbellDecision: Equatable, Sendable {
    case allowOnce, allowForSession, deny
    /// Deny, and turn command-line control off altogether.
    case denyAndTurnOff
}

/// What the launch arguments and the build change about admission. Everything here needs a
/// synthetic run, which serves only its own synthetic data root; a product launch gets the defaults
/// whatever its arguments say.
struct CLIControlLaunchOptions: Equatable, Sendable {
    /// Serve control without changing the saved setting.
    static let enableArgument = "--orbit-enable-cli-control"
    /// Ask the user about every program, the bundled `circa` included. Only ever stricter.
    static let requireApprovalArgument = "--orbit-cli-control-require-approval"

    var forceEnabled = false
    var requireApproval = false
    /// Admit any program of the same user when the build has no Team ID to check against.
    var allowsUnsignedPeers = false

    init() {}

    init(arguments: [String], isSynthetic: Bool) {
        guard isSynthetic else { return }
        forceEnabled = arguments.contains(Self.enableArgument)
        requireApproval = arguments.contains(Self.requireApprovalArgument)
        allowsUnsignedPeers = !requireApproval
    }
}

/// Runs the command-line control while the user allows it: owns the socket server, the router
/// and the peers approved for this session.
@MainActor
final class CLIControlController {
    /// Prompts shown or queued at once; more programs are refused without asking.
    static let maximumPendingPrompts = 3
    /// How long a program the user denied is refused without asking again.
    static let denialCooldown: Duration = .seconds(30)

    let locator: CLIControlSocketLocator
    let router: CLIControlRouter
    /// Drives the "Controlled by" indicator on non-private windows.
    let activityState = CLIControlActivityState()
    let appVersion: String
    let bundleID: String
    /// Set only for synthetic runs that passed `CLIControlLaunchOptions.enableArgument`.
    let forceEnabled: Bool
    let requireApproval: Bool
    let allowsUnsignedPeers: Bool
    /// Asks the user about a peer; replaced in tests.
    var askUser: (CLIControlPeerIdentity, Bool) async -> CLIControlDoorbellDecision = { peer, allowOnceOnly in
        await CLIControlDoorbell.ask(peer: peer, allowOnceOnly: allowOnceOnly)
    }
    var serverSigning: (teamIdentifier: String?, cdHashHex: String?) = CLIControlPeerAuthenticator.currentProcessSigning()

    private(set) var server: CLIControlSocketServer?
    private(set) var sessionApprovedKeys: Set<String> = []
    private(set) var pendingPromptKeys: Set<String> = []
    private var denials: [String: ContinuousClock.Instant] = [:]
    /// The clock of the denial cooldown; replaced in tests.
    var now: () -> ContinuousClock.Instant = { .now }
    private(set) var lastStartError: (any Error)?
    private var observation: AnyCancellable?
    private var isSettingEnabled = false
    private weak var settings: BrowserSettingsRuntime?
    private weak var app: OrbitApplication?
    /// Set by the indicator's Stop button: control stays off, even for a forced synthetic run,
    /// until the user turns the setting on again.
    private(set) var wasStoppedByUser = false
    /// The setting write started by the last emergency stop, kept for tests.
    private(set) var pendingSettingWrite: Task<Void, Never>?
    private var prompts: Task<Void, Never>?
    private static let log = Logger(subsystem: "local.orbit", category: "cli-control")

    init(app: OrbitApplication?, locator: CLIControlSocketLocator, appVersion: String, bundleID: String, forceEnabled: Bool = false,
         requireApproval: Bool = false, allowsUnsignedPeers: Bool = false) {
        self.locator = locator
        self.appVersion = appVersion
        self.bundleID = bundleID
        self.forceEnabled = forceEnabled
        self.requireApproval = requireApproval
        self.allowsUnsignedPeers = allowsUnsignedPeers
        self.app = app
        router = CLIControlRouter(app: app, appVersion: appVersion, bundleID: bundleID)
        router.configureLimit(in: locator.dataRoot)
        router.socketPath = { [locator] in locator.socketURL.path }
        activityState.onStop = { [weak self] in self?.emergencyStop() }
    }

    var isRunning: Bool { server?.isRunning == true }

    /// Follows `allowCommandLineControl`: the server starts when it turns on and stops, closing
    /// every connection and removing the socket, when it turns off. No restart is needed.
    func observe(_ settings: BrowserSettingsRuntime) {
        self.settings = settings
        observation = settings.$document
            .map(\.allowCommandLineControl)
            .removeDuplicates()
            .sink { [weak self] enabled in
                MainActor.assumeIsolated { self?.settingChanged(enabled) }
            }
        settingChanged(settings.document.allowCommandLineControl)
    }

    func settingChanged(_ enabled: Bool) {
        // Turning the setting on again lifts a stop requested from the indicator.
        if enabled && !isSettingEnabled { wasStoppedByUser = false }
        if !enabled && isSettingEnabled { router.resetLimit() }
        isSettingEnabled = enabled
        apply((enabled || forceEnabled) && !wasStoppedByUser)
    }

    private func apply(_ enabled: Bool) {
        if enabled { start() } else { stop() }
    }

    /// The indicator's Stop button: drops every connection and in-flight request at once,
    /// removes the socket, forgets session approvals and turns the setting off.
    func emergencyStop() {
        wasStoppedByUser = true
        stop()
        activityState.reset()
        guard let settings, settings.document.allowCommandLineControl else { return }
        pendingSettingWrite = Task { @MainActor in
            do { try await settings.setAllowCommandLineControl(false) }
            catch { Self.log.error("CLI control setting could not be turned off: \(String(describing: error), privacy: .public)") }
        }
    }

    /// Runs one request from `peer`. Methods that change state or look into a page raise the
    /// indicator; inventory calls do not.
    func handle(_ request: CLIControlRequest, peer: CLIControlPeerIdentity) async -> CLIControlResponse {
        guard CLIControlRouter.raisesIndicator(request.method) else { return await router.handle(request) }
        let token = activityState.beginMutation(caller: CLIControlUntrustedContent.sanitizeSingleLine(peer.displayName))
        defer { activityState.endMutation(token: token) }
        installIndicators()
        return await router.handle(request)
    }

    /// Puts the indicator on every non-private window, including windows opened since the last
    /// command. Idempotent.
    func installIndicators() {
        guard let app else { return }
        for controller in app.windows.windows.values where app.privateWindows[controller.id] == nil {
            controller.installCLIControlIndicator(activityState)
        }
    }

    func start() {
        guard server == nil else { return }
        let configuration = CLIControlSocketServer.Configuration(locator: locator, appVersion: appVersion, bundleID: bundleID)
        let server = CLIControlSocketServer(configuration: configuration,
            authorize: { [weak self] peer in await self?.authorize(peer) ?? false },
            handleWithPeer: { [weak self] request, peer in
                guard let self else { return .failure(id: request.id, .controlDisabled, "Command-line control is off.") }
                return await handle(request, peer: peer)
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
        router.diffs = .init()
        sessionApprovedKeys.removeAll()
        denials.removeAll()
    }

    func detach() {
        observation = nil
        stop()
        activityState.reset()
    }

    /// Admits a peer: automatically when policy allows, otherwise after asking the user. Prompts
    /// are shown one at a time. To keep programs from flooding the user, one program has at most one
    /// prompt, few prompts wait at once, and a denied program is refused for a while without asking.
    /// The calling task is cancelled when the program disconnects or control is turned off: its
    /// prompt is then skipped or dismissed, and refuses.
    func authorize(_ peer: CLIControlPeerIdentity) async -> Bool {
        guard let server else { return false }
        let verdict = CLIControlPeerAuthenticator.evaluate(peer: peer, serverUID: geteuid(),
            serverTeamID: serverSigning.teamIdentifier, serverCDHashHex: serverSigning.cdHashHex,
            bundledCLIIdentifier: CLIControlPeerAuthenticator.bundledCLIIdentifier(appBundleID: bundleID),
            allowSameUIDWithoutTeam: allowsUnsignedPeers, requireApproval: requireApproval, approvedKeys: sessionApprovedKeys)
        switch verdict {
        case .allowAutomatic: return true
        case .deny(let reason):
            Self.log.notice("CLI control refused a peer: \(reason, privacy: .public)")
            return false
        case .prompt(let allowOnceOnly):
            guard !Task.isCancelled else { return false }
            let promptKey = CLIControlPeerAuthenticator.promptKey(for: peer)
            let instant = now()
            denials = denials.filter { $0.value.duration(to: instant) < Self.denialCooldown }
            guard denials[promptKey] == nil, !pendingPromptKeys.contains(promptKey),
                  pendingPromptKeys.count < Self.maximumPendingPrompts else {
                Self.log.notice("CLI control refused a peer without asking: too many requests")
                return false
            }
            pendingPromptKeys.insert(promptKey)
            defer { pendingPromptKeys.remove(promptKey) }
            let previous = prompts
            let decision = Task { @MainActor [weak self, askUser] () -> CLIControlDoorbellDecision in
                await previous?.value
                guard let self, self.server === server, !Task.isCancelled else { return .deny }
                return await askUser(peer, allowOnceOnly)
            }
            prompts = Task { _ = await decision.value }
            let answer = await decision.controlValue
            // Control was turned off, or the program left: there is nothing to admit or to hold against it.
            guard self.server === server, !Task.isCancelled else { return false }
            switch answer {
            case .deny:
                denials[promptKey] = now()
                return false
            case .denyAndTurnOff:
                emergencyStop()
                return false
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
    /// The buttons in order. The first one answers Return, so it always denies.
    static func choices(allowOnceOnly: Bool) -> [(title: String, decision: CLIControlDoorbellDecision)] {
        var choices: [(title: String, decision: CLIControlDoorbellDecision)] = [(uiText("Deny"), .deny)]
        if !allowOnceOnly { choices.append((uiText("Allow for Session"), .allowForSession)) }
        choices.append((uiText("Allow Once"), .allowOnce))
        choices.append((uiText("Deny and Turn Off"), .denyAndTurnOff))
        return choices
    }

    static func decision(for response: NSApplication.ModalResponse, allowOnceOnly: Bool) -> CLIControlDoorbellDecision {
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let choices = choices(allowOnceOnly: allowOnceOnly)
        return choices.indices.contains(index) ? choices[index].decision : .deny
    }

    static func alert(peer: CLIControlPeerIdentity, allowOnceOnly: Bool) -> OrbitFrostAlert {
        let alert = OrbitFloatingMaterial.alert()
        alert.alertStyle = .warning
        alert.messageText = uiFormat("Allow “%@” to Control Circa?", singleLine(peer.displayName))
        let program = peer.executablePath.map(singleLine) ?? uiText("Unknown program")
        var informative = uiFormat("This program wants to read and control your open tabs from the command line. Private windows are never exposed.\n\nProgram: %@\nSignature: %@",
                                   program, signature(of: peer))
        if allowOnceOnly {
            informative += "\n\n" + uiText("Shells and interpreters can only be allowed once, because they can run any script.")
        }
        alert.informativeText = informative
        for (index, choice) in choices(allowOnceOnly: allowOnceOnly).enumerated() {
            // Return denies: a stray key press must never grant control.
            alert.addButton(withTitle: choice.title).keyEquivalent = index == 0 ? "\r" : ""
        }
        return alert
    }

    /// Shown without a modal session, so pages, other requests and the Stop button keep working.
    static func ask(peer: CLIControlPeerIdentity, allowOnceOnly: Bool, timeout: Duration = .seconds(60)) async -> CLIControlDoorbellDecision {
        let response = await alert(peer: peer, allowOnceOnly: allowOnceOnly).presentStandalone(timeout: timeout)
        return decision(for: response, allowOnceOnly: allowOnceOnly)
    }

    /// The program chooses its own file name: it must not add lines to the prompt or reorder them.
    private static func singleLine(_ text: String) -> String { CLIControlUntrustedContent.sanitizeSingleLine(text) }

    static func signature(of peer: CLIControlPeerIdentity) -> String {
        guard let identifier = peer.signingIdentifier else { return uiText("No valid signature") }
        guard peer.isTeamVerified, let team = peer.teamIdentifier, !team.isEmpty else { return singleLine(identifier) }
        return singleLine(identifier) + " (" + team + ")"
    }
}

// MARK: - Application wiring

extension OrbitApplication {
    /// Prepares command-line control once the environment exists. Nothing listens until the user
    /// turns the setting on (or a synthetic run passes `--orbit-enable-cli-control`).
    func configureCLIControl() {
        guard cliControl == nil, let environment, let dataRoot = cliControlDataRoot(environment) else { return }
        let launch = CLIControlLaunchOptions(arguments: ProcessInfo.processInfo.arguments, isSynthetic: activeSyntheticDataGuard() != nil)
        let info = Bundle.main.infoDictionary ?? [:]
        let controller = CLIControlController(app: self, locator: CLIControlSocketLocator(dataRoot: dataRoot),
            appVersion: info["CFBundleShortVersionString"] as? String ?? "0",
            bundleID: Bundle.main.bundleIdentifier ?? "", forceEnabled: launch.forceEnabled,
            requireApproval: launch.requireApproval, allowsUnsignedPeers: launch.allowsUnsignedPeers)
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
