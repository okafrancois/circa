import AppKit
import BrowserCore
import BrowserShell

/// An opt-in, confined first-run exercise. It never reads installed browser data or system storage.
@MainActor
enum OrbitOnboardingProof {
    private enum Failure: Error { case state(String), ownership, timeout }

    static func start(_ controller: OrbitWelcomeWindowController, application: OrbitApplication) {
        guard OrbitOnboardingSyntheticSeam.isActive, CommandLine.arguments.contains("--orbit-proof-onboarding"),
              let configuration = activeSiteSessionConfiguration(), configuration.usesMockKeychain,
              let confinement = activeSyntheticDataGuard() else { return }
        let output = configuration.dataRoot.appendingPathComponent("onboarding-proof", isDirectory: true)
        guard (try? confinement.checkInside(output)) != nil else { return }
        Task { @MainActor in
            var result: [String: Any] = [:]
            do {
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                try await wait(15) { controller.window?.isVisible == true && controller.welcome.button.isEnabled }
                guard let cover = controller.window, let mark = controller.welcome.mark.image,
                      mark === OrbitInterfaceMark.welcome(for: cover.effectiveAppearance) else { throw Failure.state("welcome") }
                let dark = OrbitAppearance.isDark(cover.effectiveAppearance)
                result["dark"] = dark
                let guided = CommandLine.arguments.contains("--orbit-proof-first-space")
                guard owns(cover) else { throw Failure.ownership }
                cover.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                try await wait(2) { cover.isKeyWindow && owns(cover) }
                try String(cover.windowNumber).write(to: output.appendingPathComponent("window-id"), atomically: true, encoding: .utf8)
                try await Task.sleep(for: .seconds(2))
                try await capture(cover, to: output.appendingPathComponent("welcome.png"))
                if guided, let model = controller.setup {
                    guard owns(cover) else { throw Failure.ownership }
                    controller.welcome.playIntro()
                    try await Task.sleep(for: .milliseconds(2300))
                    try await press(controller.welcome.button)
                    try await wait(5) { model.sources != nil }
                    try await capture(cover, to: output.appendingPathComponent("import.png"))
                    guard owns(cover) else { throw Failure.ownership }
                    model.page = .space
                    for i in [0, 2, 3, 6] {
                        try await Task.sleep(for: .milliseconds(240))
                        guard owns(cover) else { throw Failure.ownership }
                        model.togglePin(i)
                    }
                    try await capture(cover, to: output.appendingPathComponent("space.png"))
                    try await Task.sleep(for: .milliseconds(700))
                    guard owns(cover) else { throw Failure.ownership }
                    model.page = .demo
                    try await capture(cover, to: output.appendingPathComponent("demo.png"))
                    try await Task.sleep(for: .milliseconds(500))
                    guard owns(cover) else { throw Failure.ownership }
                    model.summarized = true
                    try await Task.sleep(for: .milliseconds(700))
                    guard owns(cover) else { throw Failure.ownership }
                    model.configure()
                    model.choices.provider = .codex
                    try await capture(cover, to: output.appendingPathComponent("ai.png"))
                    try await Task.sleep(for: .seconds(1))
                    guard owns(cover) else { throw Failure.ownership }
                    model.finish(includeAI: true)
                } else { try await press(controller.welcome.skip) }
                try await wait(15) {
                    NSApp.windows.contains { $0.isKeyWindow && $0.windowController is OrbitWindowController }
                }
                guard let window = NSApp.keyWindow, let browser = window.windowController as? OrbitWindowController else {
                    throw Failure.state("browser-window")
                }
                await browser.session.waitForPendingCommands()
                await browser.palette.waitForResults()
                try await Task.sleep(for: .milliseconds(500))
                try await capture(window, to: output.appendingPathComponent("main.png"))
                guard let record = try BrowserOnboardingFiles.load(dataDirectory: configuration.dataRoot),
                      record.state == .completed, record.importChoice == nil, record.syncChoice == nil,
                      record.defaultBrowserChoice == nil, (record.favourites?.count ?? 0) == (guided ? 4 : 0) else { throw Failure.state("record") }
                guard let space = browser.session.catalog?.spaces.first, space.theme == OrbitOnboardingFirstSpace.neutral,
                      browser.sidebar.page.usesDefaultMark, OrbitAppearance.isDark(window.effectiveAppearance) == dark else {
                    throw Failure.state("first-space")
                }
                guard browser.palette.isPresented, browser.palette.mode == .newTab,
                      browser.palette.view.showsInterfaceMark, browser.palette.view.input.currentEditor() != nil,
                      (guided ? browser.session.organization?.favorites.count == 4 : browser.session.snapshot?.tabs.isEmpty == true) else { throw Failure.state("new-tab") }
                try await Task.sleep(for: .seconds(2))
                if CommandLine.arguments.contains("--orbit-proof-settings") {
                    for section in [BrowserSettingsSection.appearance, .spaces, .about] {
                        application.showSettings(section: section)
                        // AppKit can assign key status before the deferred window is
                        // registered with WindowServer. Require both before inspecting it.
                        try await wait(5) {
                            guard let panel = application.settingsWindow, let window = panel.window else { return false }
                            return window.isKeyWindow && window.isVisible && owns(window)
                                && panel.model.settingsSection == section && window.title == section.title
                        }
                        try await Task.sleep(for: .milliseconds(750))
                        guard let settings = application.settingsWindow?.window, owns(settings) else { throw Failure.ownership }
                        guard OrbitAppearance.isDark(settings.effectiveAppearance) == dark else {
                            throw Failure.state("settings-appearance")
                        }
                        try await capture(settings, to: output.appendingPathComponent(section.rawValue + ".png"))
                    }
                }
                result["success"] = true
            } catch {
                result["success"] = false
                result["failure"] = String(describing: error)
            }
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: output.appendingPathComponent("result.json"), options: .atomic)
            }
            application.confirmQuit = { .quit }
            NSApp.terminate(nil)
        }
    }

    private static func wait(_ seconds: Double, _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while !condition() {
            guard ContinuousClock.now < end else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private static func owns(_ window: NSWindow) -> Bool {
        let rows = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window.windowNumber)) as? [[String: Any]]
        return rows?.contains { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() } == true
    }

    private static func press(_ view: NSButton) async throws {
        guard let window = view.window else { throw Failure.ownership }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await wait(1) { window.isKeyWindow && owns(window) }
        guard owns(window), view.window === window else { throw Failure.ownership }
        view.performClick(nil)
    }

    private static func capture(_ window: NSWindow?, to file: URL) async throws {
        guard let window else { throw Failure.ownership }
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        guard owns(window) else { throw Failure.ownership }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l", String(window.windowNumber), file.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.state("capture") }
    }
}
