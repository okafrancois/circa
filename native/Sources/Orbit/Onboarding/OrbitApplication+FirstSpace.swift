import AppKit
import BrowserCore
import BrowserShell
import BrowserEngine
import SwiftUI

extension OrbitApplication {
    func configureFirstSpace(_ welcome: OrbitWelcomeWindowController, profile: ProfileID, directory: URL, synthetic: Bool) {
        guard let environment else { return }
        let setup = OrbitSetupModel(ai: environment.ai, synthetic: synthetic)
        setup.load = { [weak self] in
            guard let self else { return ([], .unavailable) }
            return (await onboardingSources(synthetic: synthetic), onboardingSyncAvailability())
        }
        setup.checkProviders = { [weak environment] in
            guard let environment else { return }
            environment.ai.refresh(keepRunning: environment.settings.document.ai.isEnabled)
        }
        setup.apply = { [weak self, weak welcome] record, choices in
            guard let self, let welcome, onboarding === welcome, !isPreparingToQuit else { throw CancellationError() }
            let seam = OrbitOnboardingSyntheticSeam.self
            if synthetic {
                if choices.tools.install { seam.record("installCLI", dataDirectory: directory) }
                if choices.tools.control { seam.record("enableCLI", dataDirectory: directory) }
                if !choices.tools.skills.isEmpty { seam.record("installSkills", dataDirectory: directory) }
                if choices.provider != nil { seam.record("enableAI", dataDirectory: directory) }
                if record.syncChoice == true { seam.record("sync", value: true, dataDirectory: directory) }
            } else {
                try await Self.installSetupTools(choices.tools)
                if record.syncChoice == true && !environment.sync.enabled {
                    guard onboardingSyncAvailability() == .available else { throw SetupError.sync }
                    try await environment.sync.setEnabled(true)
                }
                if let provider = choices.provider {
                    let statuses = environment.ai.statuses
                    guard statuses[provider]?.state.isReady == true else { throw SetupError.provider }
                    let defaults = Self.setupDefaults(provider, statuses: statuses)
                    try await environment.settings.updateAI { preferences in
                        preferences.isEnabled = true
                        preferences.readsCurrentTabOnRequest = choices.readPage
                        preferences.helpers = choices.helpers
                        preferences.defaultModels = defaults
                    }
                    environment.ai.refresh(keepRunning: true)
                }
            }

            if let sites = record.favourites, !sites.isEmpty {
                // Seed only missing entries. A previously observed, authenticated icon wins.
                for site in sites {
                    if environment.sidebarIconMemory.image(profile: profile, home: site.url) != nil { continue }
                    if let store = environment.favoriteIcons {
                        if let prior = await store.cachedImage(profile: profile, home: site.url) {
                            if let image = await prior.nativeImage() {
                                environment.sidebarIconMemory.put(image, profile: profile, home: site.url)
                            }
                            continue
                        }
                        if let data = OrbitSetupArt.png(site), let pixels = BrowserFaviconImage(sourceURL: site.url, png: data) {
                            await store.put(pixels, profile: profile, home: site.url)
                        }
                    }
                    environment.sidebarIconMemory.put(OrbitSetupArt.icon(site), profile: profile, home: site.url)
                }
                try await environment.store.addOnboardingFavourites(sites, in: profile)
                environment.scheduleSave()
                for window in heldOnboardingWindows {
                    window.session.synchronizeOrganization()
                    await window.session.waitForPendingCommands()
                }
            }
            guard !isPreparingToQuit, onboarding === welcome else { throw CancellationError() }
            if !synthetic && choices.tools.control {
                try await environment.settings.setAllowCommandLineControl(true)
                guard cliControl?.isRunning == true else {
                    try await environment.settings.setAllowCommandLineControl(false)
                    throw SetupError.control
                }
            }
            let first = heldOnboardingWindows.first?.window
            let offerDefault = pendingExternalURLs.isEmpty && record.importChoice == nil
            completeOnboarding(record, controller: welcome, dataDirectory: directory)
            if let first, offerDefault { offerDefaultBrowser(in: first, synthetic: synthetic, directory: directory) }
        }
        welcome.setup = setup
    }

    static func setupDefaults(_ provider: BrowserAIProviderID, statuses: [BrowserAIProviderID: BrowserAIProviderStatus])
        -> [BrowserAIUse: BrowserAIModelChoice] {
        var result: [BrowserAIUse: BrowserAIModelChoice] = [:]
        for use in BrowserAIUse.allCases {
            result[use] = BrowserAIPolicy.choices(for: use, statuses: statuses).first { $0.provider == provider }
        }
        return result
    }

    private static func installSetupTools(_ tools: OrbitSetupModel.Tools) async throws {
        guard tools.install || !tools.skills.isEmpty else { return }
        let installer = CLIControlCommandInstaller()
        guard !installer.isSynthetic, let executable = installer.bundledCLIURL else { throw SetupError.install }
        if tools.install {
            switch installer.status() {
            case .installed: break
            case .notInstalled:
                guard case .installed = try installer.install() else { throw SetupError.install }
            default: throw SetupError.install
            }
        }
        // The bundled command validates each destination and never replaces an existing skill.
        for destination in tools.skills.sorted() {
            try await Task.detached {
                let process = Process()
                process.executableURL = executable
                process.arguments = ["skills", "install", destination]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw SetupError.skills }
            }.value
        }
    }

    private func offerDefaultBrowser(in window: NSWindow, synthetic: Bool, directory: URL) {
        let service = BrowserDefaultBrowserService()
        guard synthetic || (service.canRequest() && !service.status().isOrbit), let root = window.contentView else { return }
        let banner = NSHostingView(rootView: OrbitDefaultOffer { _ in })
        banner.rootView = OrbitDefaultOffer { [weak banner] accept in
            banner?.removeFromSuperview()
            guard accept else { return }
            if synthetic {
                OrbitOnboardingSyntheticSeam.record("defaultBrowser", dataDirectory: directory)
            } else {
                Task {
                    do { try await service.request() }
                    catch { NSApp.presentError(error) }
                }
            }
        }
        banner.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -22),
            banner.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            banner.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -32)
        ])
    }
}

private struct OrbitDefaultOffer: View {
    var choose: (Bool) -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
            Text(uiText("Make Circa your default browser?")).fontWeight(.medium)
            Button(uiText("Use Circa")) { choose(true) }
            Button { choose(false) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).accessibilityLabel(uiText("Later"))
        }.padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

private enum SetupError: LocalizedError {
    case sync, provider, install, skills, control
    var errorDescription: String? {
        switch self {
        case .sync: BrowserText.string("iCloud sync is unavailable on this Mac.")
        case .provider: BrowserText.string("This AI provider is unavailable. Choose another or continue without AI.")
        case .install: BrowserText.string("Could not install circa. Check the command in Settings.")
        case .skills: BrowserText.string("Could not install the selected skills. Check the destination folders.")
        case .control: BrowserText.string("Command-line control could not start. Try again in Settings.")
        }
    }
}
