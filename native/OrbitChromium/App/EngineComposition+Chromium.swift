import AppKit
import BrowserCore
import BrowserEngine
import ChromiumEngine
import OrbitChromiumBridge
import Darwin
import Foundation


typealias ActiveEngine = ChromiumBrowserEngine
typealias OrbitEnvironment = BrowserEnvironment<ActiveEngine>
typealias OrbitWindowController = BrowserWindowController<ActiveEngine>

/// Hosted Chrome-style tabs (D-chrome) on the patched CEF; Alloy on the stock SDK.
@MainActor
func makeActiveEngine() -> ActiveEngine {
    let engine = ChromiumBrowserEngine(persistence: .persistent, hostedWhenAvailable: true)
    // Protected-streaming tabs (WebKit) keep their cookies per profile in the product. WebKit
    // stores them in its own container, outside the data root: confined runs stay memory-only.
    engine.webContentPersistence = activeSyntheticDataGuard() == nil ? .persistent : .ephemeral
    return engine
}

/// A separate engine instance uses the already-running runtime; it never starts or stops CEF.
@MainActor
func makePrivateEngine() -> ActiveEngine {
    ChromiumBrowserEngine(persistence: .ephemeral, hostedWhenAvailable: true)
}

/// Written once by `OrbitLauncher.run()` before the runtime and AppKit start, then only read.
nonisolated(unsafe) private var launchedConfiguration: OrbitProductConfiguration?

func activeSiteSessionConfiguration() -> OrbitProductConfiguration? { launchedConfiguration }

@MainActor private var launchSettingsStore: BrowserSettingsStore?
@MainActor func activeStartupSettingsStore() -> BrowserSettingsStore? { launchSettingsStore }

/// Session file used without `--session-file` or `--ephemeral`: `<data root>/session.json`.
func activeDefaultSessionFile() -> URL {
    if let launchedConfiguration { return launchedConfiguration.sessionFile }
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return OrbitProductConfiguration.personalDataRoot(applicationSupport: support).appendingPathComponent("session.json")
}

/// A synthetic (mock Keychain) run keeps every session file inside its synthetic data root.
func activeSyntheticDataGuard() -> SyntheticDataGuard? { launchedConfiguration?.syntheticGuard }

/// Written once by `OrbitLauncher.run()` before the runtime populates `Chromium/`.
nonisolated(unsafe) private var launchedEngineRootHadData = false

/// The engine root held data before this launch started the runtime (first-run onboarding).
func activeEngineRootHadDataAtLaunch() -> Bool { launchedEngineRootHadData }

/// The stable signing certificate's SHA-1, built in by CMake (`ORBIT_STABLE_SIGNING_ROOT`, from the
/// local identity's public `identity.json`); empty when the build had none: product mode refuses.
func activeDeveloperSigningTeam() -> String? { OrbitStableSigning.developerTeamID }

func activeStableSigningRoot() -> String? { OrbitStableSigning.rootSHA1.isEmpty ? nil : OrbitStableSigning.rootSHA1 }

/// Optional replacement of the product start-up (the hidden smoke build supplies one; the product
/// build's `ProductLaunchHooks.swift` returns nil).
@MainActor
protocol OrbitLaunchHooks: AnyObject {
    var runtimeSwitches: [String] { get }
    /// Prohibited activation policy, no Dock icon (hidden runs only).
    var hiddenApplication: Bool { get }
    /// Before CEF creates anything.
    func willStartRuntime(_ configuration: OrbitProductConfiguration)
    /// Replaces the product start-up once the runtime is ready.
    func runtimeDidBecomeReady(_ configuration: OrbitProductConfiguration)
}

/// CEF owns the message loop: the runtime starts before `NSApplication.shared` exists, then the
/// ready callback installs Orbit.
/// - Configuration: `OrbitProductConfiguration` from the arguments and Info.plist. Without either,
///   the personal data root and the real Keychain item `Orbit Safe Storage`.
/// - Cold launch: `ColdLaunchOpenQueue` owns the `GURL`/`odoc` handlers from before CEF starts and
///   hands queued requests to `application(_:open:)` once the delegate exists.
/// - Termination: the bridge's `ACRApplication terminate:` asks `applicationShouldTerminate` (session
///   save, surface release, `await engine.shutdown()`), quits the runtime only after the positive
///   reply, then `CefShutdown` runs and this process exits with the runtime status.
@MainActor
enum OrbitLauncher {
    private static var delegate: OrbitApplication?
    private static var finishedLaunching = false
    private static var launchObserver: NSObjectProtocol?
    /// AppKit posted `didFinishLaunching`. The runtime can become ready before or after it; a
    /// delegate installed before it receives `applicationDidFinishLaunching` from AppKit.
    static var hasFinishedLaunching: Bool { finishedLaunching }

    /// Held for the life of the process: one running Orbit per data root.
    private static var dataRootLock: OrbitDataRootLock?

    static var siteSessionResult: ArcSiteSessionResult?
    static var siteSessionFailed = false

    static func run() {
        // A relaunch may exec faster than the parent releases its recovery/session locks.
        // Wait outside CEF and before opening the root, preserving the normal quit sequence.
        if let option = CommandLine.arguments.first(where: { $0.hasPrefix("--orbit-relaunch-parent=") }),
           let parent = Int32(option.dropFirst("--orbit-relaunch-parent=".count)), parent > 1, parent != getpid() {
            let deadline = Date().addingTimeInterval(30)
            while kill(parent, 0) == 0 {
                guard Date() < deadline else { exit(75) }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        let configuration: OrbitProductConfiguration
        do {
            // Product admission first (nothing is created for a refused build), then the
            // directories, the exclusive data root lock and the synthetic session confinement.
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let prepared = try OrbitProductLaunch.prepare(arguments: CommandLine.arguments,
                                                         infoDictionary: Bundle.main.infoDictionary ?? [:],
                                                         applicationSupport: support, build: .current())
            configuration = prepared.0
            dataRootLock = prepared.1
            launchedConfiguration = configuration
            launchedEngineRootHadData = BrowserOnboardingEligibility.directoryHasEntries(configuration.engineRoot)
        } catch is OrbitRecoveryFailure {
            FileHandle.standardError.write(Data("orbit: authentication recovery refused before runtime\n".utf8))
            exit(65)
        } catch {
            FileHandle.standardError.write(Data("orbit: \(error)\n".utf8))
            exit(64)
        }
        launchObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: nil
        ) { _ in MainActor.assumeIsolated { OrbitLauncher.finishedLaunching = true } }
        BrowserPerformance.mark(.admission)
        OrbitPerformanceProbe.pauseBeforeRuntime(configuration)
        var runtimeStatus: Int32 = 0
        do {
            if OrbitOnboardingStartup.shouldRun(configuration: configuration, engineRootHadData: launchedEngineRootHadData) {
                guard let initialLock = dataRootLock else { throw OrbitRecoveryFailure.unsafeFilesystem }
                try OrbitAuthenticationStartup.run(configuration: configuration, lock: initialLock,
                    beforeStructuralRecovery: { try prepareAuthenticationRun(configuration, beginPasswords: false) }, runtimeStart: {})
                try OrbitOnboardingStartup.run(configuration: configuration, engineRootHadData: launchedEngineRootHadData)
            }

            guard let lock = dataRootLock else { throw OrbitRecoveryFailure.unsafeFilesystem }
            // Load-only root registration admission precedes every hook, CEF and restore.
            // Mock runs have no system storage fallback; untouched roots do not access it.
            try OrbitAuthenticationStartup.run(configuration: configuration, lock: lock, beforeStructuralRecovery: {
                try prepareAuthenticationRun(configuration)
            }) {
                BrowserPerformance.mark(.authentication)
                try prepareEngineMigrationBackup(configuration)
                purgeEngineHistory(configuration)
                sweepRemovedProfileData(configuration)
                processSiteSessionImport(configuration)
                sweepOrphanedPasswordJournals(configuration)
                runtimeStatus = startRuntime(configuration)
            }
        } catch {
            FileHandle.standardError.write(Data("orbit: authentication recovery refused before runtime\n".utf8))
            exit(65)
        }
        finishRuntime(runtimeStatus, configuration: configuration)
    }

    private static var authenticationRecoveryRelaunch = false
    private static var provisionedExtensions: [BrowserExtensionImportStage] = []
    private static var authenticationRun: BrowserAuthenticationRun?
    private static var pendingExtensionStages: [BrowserExtensionImportStage]?
    private static func startupExtensionStages(_ configuration: OrbitProductConfiguration) throws -> [BrowserExtensionImportStage] {
        if let stages = pendingExtensionStages { return stages }
        let stages = try BrowserExtensionImportStage.pending(dataRoot: configuration.dataRoot)
        pendingExtensionStages = stages
        return stages
    }

    private static func prepareAuthenticationRun(_ configuration: OrbitProductConfiguration, beginPasswords: Bool = true) throws {
        if let recovery = try BrowserImportRecovery.open(at: configuration.dataRoot) {
            if recovery.needsRecovery {
                // The bridge must own NSApplication even when recovery precedes CEF.
                _ = (NSClassFromString("ACRApplication") as? NSApplication.Type)?.shared
                BrowserImportUISynthetic.applyAppearance()
                let choice = ImportRecoveryAlert.choose()
                let fallback = try recovery.recover(choice, holdingLock: true, checkpoint: { try ChromiumImportRecoveryProbe.checkpoint($0, configuration: configuration) })
                try OrbitOnboardingImportRecovery.didRestore(configuration: configuration)
                try ChromiumImportRecoveryProbe.checkpoint("recovered", configuration: configuration)
                if fallback { ImportRecoveryAlert.showQuarantineNotice() }
            } else { try recovery.finishCompleted() }
        }
        guard try BrowserAuthenticationRun.exists(dataRoot: configuration.dataRoot) else {
            try ImportRecoveryAlert.recoverStructural(sessionFile: configuration.sessionFile)
            return
        }
        let key = try ChromiumAuthenticationStartup.recoveryKey(configuration)
        let run = try BrowserAuthenticationRun.open(dataRoot: configuration.dataRoot, recoveryKey: key, checkpoint: { try ChromiumImportRecoveryProbe.checkpoint($0, configuration: configuration) })
        guard [.passwordsPending, .verified, .restored].contains(run.status.phase) else {
            _ = (NSClassFromString("ACRApplication") as? NSApplication.Type)?.shared
            _ = ImportRecoveryAlert.choose()
            try run.restore(confirmDeletingLaterChanges: true, usage: ImportRecoveryAlert.OfflineUsage(), holdingLock: true)
            try OrbitOnboardingImportRecovery.reconcile(run.status, configuration: configuration)
            return
        }
        try OrbitOnboardingImportRecovery.reconcile(run.status, configuration: configuration)
        // Mark the startup attempt before CEF can mutate Local State or open a profile.
        if beginPasswords, try startupExtensionStages(configuration).isEmpty, run.status.phase == .passwordsPending { try run.beginPasswordApplication() }
        authenticationRun = run
    }

    /// Keep a private copy before the engine can mutate profiles. A failed copy refuses startup
    /// so an update cannot silently proceed without its recovery snapshot; a later launch retries.
    private static func prepareEngineMigrationBackup(_ configuration: OrbitProductConfiguration) throws {
        let info = Bundle.main.infoDictionary ?? [:]
        let build = "\(info["CFBundleShortVersionString"] as? String ?? "unknown") (\(info["CFBundleVersion"] as? String ?? "unknown"))"
        do {
            try BrowserEngineMigrationBackup.prepareLaunch(dataRoot: configuration.dataRoot,
                                                          engineRoot: configuration.engineRoot, build: build)
        } catch {
            // Fixed categories and numeric codes only; paths and profile contents stay private.
            let failure = error as NSError
            let category = error is BrowserEngineMigrationBackup.Failure ? "unsafe-snapshot-path" : "copy-or-write"
            FileHandle.standardError.write(Data("orbit: engine migration backup refused category=\(category) code=\(failure.code)\n".utf8))
            throw error
        }
    }

    /// Deletes the engine history files of profiles whose history was cleared (or removed) in an
    /// earlier run, before CEF opens them. A failure keeps the request for the next launch and
    /// never blocks startup; only a fixed category is reported.
    private static func purgeEngineHistory(_ configuration: OrbitProductConfiguration) {
        do {
            try BrowserEngineHistoryPurge.performPending(dataRoot: configuration.dataRoot, engineRoot: configuration.engineRoot)
        } catch {
            FileHandle.standardError.write(Data("orbit: engine history purge deferred category=\(error)\n".utf8))
        }
    }

    /// Removed profiles leave nothing behind outside their directory: their caches under the
    /// user's Caches folder (personal data roots only; synthetic roots keep caches inside the
    /// profile directory) and their copies in the migration backups. Runs before CEF opens any
    /// profile; orphan cache trees are renamed now and deleted in the background. A failure
    /// never blocks startup and is reported with a fixed category only.
    private static func sweepRemovedProfileData(_ configuration: OrbitProductConfiguration) {
        do {
            try BrowserEngineMigrationBackup.pruneRemovedProfiles(dataRoot: configuration.dataRoot,
                                                                  engineRoot: configuration.engineRoot)
        } catch {
            FileHandle.standardError.write(Data("orbit: engine backup prune deferred category=\(error)\n".utf8))
        }
        guard let cacheRoot = BrowserEngineProfileCache.cacheRoot(engineRoot: configuration.engineRoot) else { return }
        do {
            try BrowserEngineProfileCache.sweep(cacheRoot: cacheRoot, engineRoot: configuration.engineRoot)
        } catch {
            FileHandle.standardError.write(Data("orbit: engine cache sweep deferred category=\(error)\n".utf8))
        }
        Task.detached(priority: .background) { try? BrowserEngineProfileCache.purgeRetired(cacheRoot: cacheRoot) }
    }

    /// Erases encrypted password import journals that no job or undo point still needs.
    /// A failure never blocks startup and is reported with a fixed category only.
    private static func sweepOrphanedPasswordJournals(_ configuration: OrbitProductConfiguration) {
        do {
            let referenced = try ArcSiteSessionImport(dataRoot: configuration.dataRoot).referencedPasswordJobIDs()
            try ArcPasswordImportJournal.sweepOrphans(root: configuration.dataRoot, referenced: referenced)
        } catch {
            FileHandle.standardError.write(Data("orbit: password journal sweep deferred category=\(type(of: error))\n".utf8))
        }
    }

    private static func processSiteSessionImport(_ configuration: OrbitProductConfiguration) {
        let importer = ArcSiteSessionImport(dataRoot: configuration.dataRoot)
        do {
            if let data = try? Data(contentsOf: importer.pendingFile),
               let request = try? JSONDecoder().decode(ArcSiteSessionRequest.self, from: data), let id = request.passwordJobID {
                // Recover a crash between scheduling the connection request and activating its
                // password job. Unreadable jobs still reach the in-app recovery decision.
                try ArcPasswordImportJournal.requestStartup(root: configuration.dataRoot, id: id)
                if request.action == .restore {
                    try ArcPasswordImportPreparation.open(id, configuration: configuration).prepareUndo()
                }
            }
            if let data = try? Data(contentsOf: importer.pendingFile),
               let request = try? JSONDecoder().decode(ArcSiteSessionRequest.self, from: data),
               request.action == .importSessions,
               request.sourceRoot.standardizedFileURL == ArcSourceSnapshot.defaultSourceRoot.appendingPathComponent("User Data").standardizedFileURL,
               !NSRunningApplication.runningApplications(withBundleIdentifier: "company.thebrowser.Browser").isEmpty {
                throw ArcImportError.arcIsRunning
            }
            let keys: any ArcSiteSessionKeyProviding
            switch configuration.secureStorage {
            case .mockKeychain:
                // Synthetic source paths must stay outside personal Library locations too.
                if let data = try? Data(contentsOf: importer.pendingFile),
                   let request = try? JSONDecoder().decode(ArcSiteSessionRequest.self, from: data),
                   request.action == .importSessions {
                    try SyntheticDataGuard(syntheticRoot: request.sourceRoot, personalLocations: configuration.personalLocations).checkRoot()
                }
                keys = ArcSiteSessionFixtureKeys(dataRoot: configuration.dataRoot)
            case .keychain(let service, let account):
                keys = ArcSiteSessionKeychain(targetService: service, targetAccount: account)
            }
            if let data = try? Data(contentsOf: importer.pendingFile),
               let request = try? JSONDecoder().decode(ArcSiteSessionRequest.self, from: data), request.action == .importSessions {
                guard let id = request.passwordJobID else { throw BrowserAuthenticationImportError.invalidState }
                let journal = try ArcPasswordImportPreparation.open(id, configuration: configuration)
                if [.staged, .pending].contains(journal.phase) { try journal.activate() }
                siteSessionResult = try importer.consumePending(keys: journal.connectionKeys())
                try journal.clearConnectionKeys()
            } else { siteSessionResult = try importer.consumePending(keys: keys) }
        } catch {
            // Recovery must succeed before CEF opens the profile, even after an import error.
            do { try importer.recoverInterruptedImport(); try importer.cancelPending() }
            catch {
                FileHandle.standardError.write(Data("orbit: session backup restoration failed; files retained\n".utf8))
                exit(65)
            }
            siteSessionFailed = true
        }
    }

    private static func startRuntime(_ configuration: OrbitProductConfiguration) -> Int32 {
        ColdLaunchOpenQueue.shared.install()
        let hooks = orbitLaunchHooks()
        hooks?.willStartRuntime(configuration)
        // Resolve device-local credentials before loading Chromium or creating any profile.
        let storage: any BrowserSafeBrowsingKeyStorage = configuration.usesMockKeychain
            ? BrowserSafeBrowsingMockKeychain() : BrowserSafeBrowsingKeychain()
        let browsing = BrowserSafeBrowsing(storage: storage)
        BrowserSafeBrowsing.shared = browsing
        if configuration.usesMockKeychain, Bundle.main.bundleIdentifier == "lab.orbit.orbit.sec-safebrowsing",
           Bundle.main.infoDictionary?["OrbitSyntheticBundle"] as? Bool == true,
           CommandLine.arguments.contains("--orbit-safe-browsing-fixture-key") {
            try? storage.write("synthetic-invalid-safe-browsing-key")
        }
        let launch: BrowserSafeBrowsingLaunch
        do {
            let destination = configuration.sessionFile.appendingPathExtension("settings.json")
            let settings = try BrowserSettingsStore(destination: destination)
            launchSettingsStore = settings
            launch = try browsing.prepare(enabled: settings.launchDocument.safeBrowsingEnabled)
        } catch {
            // Settings/keychain damage cannot enable a service or disclose an underlying error.
            if launchSettingsStore == nil { launchSettingsStore = .unavailable() }
            launch = try! BrowserSafeBrowsingLaunch(enabled: false, storage: storage)
        }
        launch.applyEnvironment()
        var options = productRuntimeOptions(configuration, extraSwitches: hooks?.runtimeSwitches ?? [],
                                            hiddenApplication: hooks?.hiddenApplication ?? false)
        options.safeBrowsingEnabled = launch.enabled
        let overlayScrollbars = launchSettingsStore?.launchDocument.overlayScrollbars ?? false
        options.overlayScrollbars = overlayScrollbars
        BrowserOverlayScrollbars.enabledAtLaunch = overlayScrollbars
        BrowserPerformance.mark(.runtime)
        if BrowserPerformance.enabled {
            ACRSetStartupTimingCallback { phase in
                BrowserPerformance.mark(phase == 0 ? .libraryLoaded : phase == 1 ? .cefInitialize : .cefInitialized)
            }
        }
        let status = ChromiumRuntime.shared.run(options: options) {
            BrowserPerformance.mark(.cefReady)
            if let hooks {
                hooks.runtimeDidBecomeReady(configuration)
                return
            }
            Task { @MainActor in
                await BrowserPasswordStartupGate.run(root: configuration.dataRoot,
                    open: { try ArcPasswordImportPreparation.open($0, configuration: configuration) },
                    apply: { journal in
                        let engine = makeActiveEngine()
                        do {
                            guard let store = engine.passwordStore else { throw BrowserPasswordStoreError.unavailable }
                            try await ArcPasswordImportRunner.run(journal, store: store)
                            await engine.shutdown()
                        } catch { await engine.shutdown(); throw error }
                    }, completed: { journal in
                        if journal.phase == .restored {
                            try ArcSiteSessionImport(dataRoot: configuration.dataRoot).markPasswordsRestored(jobID: journal.id)
                        }
                        passwordImportResult = journal.counts
                        passwordImportRestored = journal.phase == .restored
                    }, choose: { ImportRecoveryAlert.choose() },
                    startApplication: { startAfterPasswordImport(configuration) })
            }
        }
        if let launchObserver { NotificationCenter.default.removeObserver(launchObserver) }
        return withExtendedLifetime(hooks) { status }
    }

    static var passwordImportResult: ArcPasswordImportJournal.Counts?
    static var passwordImportRestored = false

    private static func startAfterPasswordImport(_ configuration: OrbitProductConfiguration) {
        do {
            let stages = try startupExtensionStages(configuration)
            if !stages.isEmpty {
                Task { @MainActor in
                    let engine = makeActiveEngine()
                    do {
                        for stage in stages {
                            await engine.profileReady(stage.profileID)
                            try engine.stageImportedExtensions(stage.json, in: stage.profileID)
                        }
                        engine.prepareImportedExtensionProfiles(stages.map(\.profileID))
                        let deadline = ContinuousClock.now + .seconds(18)
                        while !stages.allSatisfy({ $0.isPersisted() }), ContinuousClock.now < deadline {
                            try await Task.sleep(for: .milliseconds(100))
                        }
                        guard stages.allSatisfy({ $0.isPersisted() }) else { throw BrowserEngineError.unsupportedOperation }
                        for stage in stages { try stage.retainRegistration() }
                        await engine.shutdown()
                        provisionedExtensions = stages
                        authenticationRecoveryRelaunch = true
                    } catch {
                        try? BrowserExtensionImportStage.registrationFailed(dataRoot: configuration.dataRoot)
                        await engine.shutdown()
                        FileHandle.standardError.write(Data("orbit: extension registration failed; import staging retained\n".utf8))
                    }
                    ChromiumRuntime.shared.requestQuit()
                }
                return
            }
        } catch {
            FileHandle.standardError.write(Data("orbit: extension staging unreadable; startup refused\n".utf8))
            ChromiumRuntime.shared.requestQuit()
            return
        }
            if let run = authenticationRun, run.status.phase == .passwordsApplying {
                Task { @MainActor in
                    let engine = makeActiveEngine()
                    do {
                        guard let store = engine.passwordStore else { throw BrowserPasswordStoreError.unavailable }
                        var conflicts = 0
                        for group in try run.passwordGroupsForRuntime() {
                            let counts = try await BrowserPasswordImporter.apply(group.passwords, to: store, profileID: group.profileID)
                            conflicts += counts.conflicts
                        }
                        try ChromiumImportRecoveryProbe.checkpoint("auth-passwords-applied", configuration: configuration)
                        // Local-store credentials win deterministically over conflicting account-store rows.
                        try run.markVerified(passwordConflicts: conflicts)
                        await engine.shutdown()
                    } catch {
                        await engine.shutdown()
                        FileHandle.standardError.write(Data("orbit: authentication import verification failed; recovery retained\n".utf8))
                        authenticationRecoveryRelaunch = true
                        ChromiumRuntime.shared.requestQuit()
                        return
                    }
                    startApplication(configuration)
                }
            } else { startApplication(configuration) }
    }

    /// The startup gate has returned, releasing its shared directory lock. CEF and the live
    /// session are closed; the instance lease still excludes another application on this root.
    private static func finishRuntime(_ status: Int32, configuration: OrbitProductConfiguration) {
        // This flag is set only after both the session save and pending request succeed.
        // A bounded CEF shutdown can return a nonzero status after that durable save.
        if let job = delegate?.pendingBrowserImport {
            // CEF is fully shut down. Keep the root-instance lock while the offline target takes
            // its exclusive directory lock; the replacement waits for this process to exit.
            var finished = false
            let worker = Task.detached { try await job.run() }
            let progress = ArcImportAlertPresenter(browserImport: true, canCancel: job.canCancel)
            progress.showProgress(.init(job.canCancel ? .applying : .finished)) { worker.cancel() }
            Task { @MainActor in
                do { try await worker.value }
                catch {
                    BrowserImportUISynthetic.recordFailure(error, configuration: configuration)
                    let result = BrowserImportResult(failed: true, failure: BrowserImportFailure(error))
                    try? BrowserImportMetadata.writeResult(JSONEncoder().encode(result), root: configuration.dataRoot)
                    FileHandle.standardError.write(Data("orbit: browser import stopped; launch recovery retained\n".utf8))
                }
                finished = true
            }
            while !finished {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
                while let event = NSApplication.shared.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) {
                    NSApplication.shared.sendEvent(event)
                }
                NSApplication.shared.updateWindows()
            }
            progress.hideProgress()
            delegate?.pendingBrowserImport = nil
            authenticationRecoveryRelaunch = true
        }
        do { for stage in provisionedExtensions { try stage.complete() } }
        catch { FileHandle.standardError.write(Data("orbit: extension staging completion failed; retry retained\n".utf8)); exit(65) }
        if !provisionedExtensions.isEmpty, configuration.syntheticGuard != nil,
           CommandLine.arguments.contains("--orbit-extension-import-provision-only") { exit(status) }
        if delegate?.wantsSiteSessionRelaunch == true || authenticationRecoveryRelaunch {
            dataRootLock?.release()
            relaunchForSiteSessionImport()
        }
        exit(status)
    }

    private static func startApplication(_ configuration: OrbitProductConfiguration) {
            let application = OrbitApplication()
            BrowserPerformance.mark(.applicationCreated)
            delegate = application
            OrbitPerformanceProbe.start(application: application, configuration: configuration)
            NSApplication.shared.delegate = application
            NSApplication.shared.setActivationPolicy(.regular)
            ColdLaunchOpenQueue.shared.deliver(to: application, application: NSApplication.shared)
            // AppKit calls it itself when it finishes launching after the runtime is ready.
            if finishedLaunching {
                application.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            }
    }

    private static func relaunchForSiteSessionImport() {
        let parent = getpid()
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        let workspace = NSWorkspace.shared
        let existingProcesses = Set(workspace.runningApplications.map(\.processIdentifier))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        configuration.arguments = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("--orbit-relaunch-parent=") }
            + ["--orbit-relaunch-parent=\(parent)"]
        let completed = DispatchSemaphore(value: 0)
        // LaunchServices owns the replacement independently of the terminating application.
        // Its completion runs on a concurrent queue, so it can signal after CEF's loop exits.
        workspace.openApplication(at: bundleURL, configuration: configuration) { application, error in
            if error != nil || application == nil || application?.processIdentifier == parent {
                FileHandle.standardError.write(Data("orbit: relaunch failed; import will run on next launch\n".utf8))
            }
            completed.signal()
        }
        // LaunchServices may defer its completion until the replacement finishes launching.
        // That process must first wait for this PID, so also accept its registered, live PID
        // as launch confirmation. Pump AppKit's loop so its running-app list stays current.
        let deadline = ContinuousClock.now + .seconds(10)
        while completed.wait(timeout: .now()) == .timedOut {
            if workspace.runningApplications.contains(where: {
                !existingProcesses.contains($0.processIdentifier) && $0.processIdentifier > 1 && !$0.isTerminated
                    && $0.bundleURL?.standardizedFileURL == bundleURL
            }) { return }
            guard ContinuousClock.now < deadline else {
                // Neither failure nor timeout consumes pending.json; manual launch can retry.
                FileHandle.standardError.write(Data("orbit: relaunch confirmation timed out; import remains scheduled\n".utf8))
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }
}

func activePasswordImportAvailable() -> Bool { ACRPasswordStoreAvailable() == 1 }
