import AppKit
import BrowserCore
import Testing
@testable import Orbit

extension NativeWebKitTests {
@Suite(.serialized) @MainActor
struct WelcomeWindowTests {
    @Test("The first window follows macOS and centres the welcome panel, primary action and skip action")
    func welcome() throws {
        _ = NSApplication.shared
        let controller = OrbitWelcomeWindowController { _ in }
        let window = try #require(controller.window)
        let view = controller.welcome
        defer { window.close() }
        #expect(window.appearance == nil)
        #expect(window.contentView === view)
        #expect(view.frame.size == NSSize(width: 1024, height: 640))
        #expect(view.headline.stringValue == uiText("Welcome to Circa"))
        #expect(view.button.title == uiText("Get Started"))
        #expect(view.skip.title == uiText("Skip setup"))
        #expect(view.button.keyEquivalent == "\r")
        #expect(view.button.accessibilityRole() == .button)
        #expect(view.button.accessibilityLabel() == view.button.title)
        #expect(view.headline.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont ==
                NSFont.systemFont(ofSize: 31, weight: .semibold))
        let light = try #require(OrbitInterfaceMark.welcome(for: NSAppearance(named: .aqua)!))
        let dark = try #require(OrbitInterfaceMark.welcome(for: NSAppearance(named: .darkAqua)!))
        #expect(light !== dark)
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            window.appearance = NSAppearance(named: appearance)
            view.layoutSubtreeIfNeeded()
            #expect(view.mark.image === (appearance == .aqua ? light : dark))
            #expect(view.mark.image?.representations.first is NSPDFImageRep)
            #expect(view.mark.frame == NSRect(x: 472, y: 201, width: 80, height: 80))
            #expect(view.headline.frame.minY == 301)
            #expect(view.headline.frame.midX == view.mark.frame.midX)
            let title = view.headline.attributedStringValue
            let paragraph = try #require(title.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            #expect(paragraph.alignment == .center)
            #expect(view.headline.maximumNumberOfLines == 1)
            #expect(view.headline.frame.width > title.size().width + 8)
            #expect(view.button.frame == NSRect(x: 430.5, y: 371, width: 163, height: 39))
        }
        window.setContentSize(NSSize(width: 780, height: 510))
        view.layoutSubtreeIfNeeded()
        #expect(view.mark.frame.midX == view.bounds.midX)
        #expect(view.headline.frame.midX == view.bounds.midX)
        #expect(view.button.frame.midY == view.bounds.midY + 70.5)
    }

    @Test("Skip setup waits for the real window and hands off exactly once with no implied consent")
    func firstTab() async throws {
        let directory = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("circa-welcome-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let environment = PreviewEnvironment()
        let (space, profile) = try await environment.initialContext.value
        try await environment.store.setSpaceTheme(OrbitOnboardingFirstSpace.neutral, for: space, profileID: profile)
        var presented: [OrbitWindowController] = []
        let app = OrbitApplication(environment: environment, windowPresenter: { window, _ in presented.append(window) })
        defer { app.windows.shutdown() }
        let welcome = OrbitWelcomeWindowController { controller in
            app.completeOnboarding(.init(state: .completed, step: .finish), controller: controller, dataDirectory: directory)
        }
        app.onboarding = welcome
        let button = welcome.welcome.skip
        #expect(!button.isEnabled)
        _ = button.accessibilityPerformPress()
        #expect(app.onboarding === welcome)
        app.windows.newWindow()
        await app.windows.waitForPendingCommands()
        #expect(button.isEnabled && presented.isEmpty)
        let browser = try #require(app.heldOnboardingWindows.first)
        #expect(browser.session.snapshot?.tabs.isEmpty == true)
        #expect(browser.sidebar.page.usesDefaultMark)
        let frame = welcome.window?.frame
        _ = button.accessibilityPerformPress()
        _ = button.accessibilityPerformPress()
        #expect(presented.count == 1 && presented.first === browser)
        #expect(browser.window?.frame == frame)
        #expect(app.onboarding == nil && app.heldOnboardingWindows.isEmpty)
        var launch = browser.launchNewTab
        let ready = launch.shouldPresent(isKeyWindow: true, isApplicationActive: true)
        #expect(ready)
        browser.palette.present(.newTab)
        await browser.palette.waitForResults()
        #expect(browser.contentCard.presentingNewTab)
        #expect(browser.palette.view.showsInterfaceMark)
        let commands: [BrowserCommandID] = [.newWindow, .newIncognitoWindow, .manageExtensions]
        #expect(browser.palette.results.prefix(3).map(\.action) == commands.map { .command($0) })
        browser.palette.dismiss()
        #expect(!browser.contentCard.presentingNewTab)
        let saved = try #require(try BrowserOnboardingFiles.load(dataDirectory: directory))
        #expect(saved.state == .completed && saved.step == .finish)
        #expect(saved.importChoice == nil && saved.syncChoice == nil && saved.defaultBrowserChoice == nil)
        #expect(saved.selectedProfiles == nil && saved.favourites == nil)
        #expect(BrowserOnboardingDecision.decide(admitted: true, record: saved, fresh: false) == .none)
    }

    @Test("The short welcome resumes a clean launch without discarding an earlier setup draft")
    func resume() {
        let marker = BrowserOnboardingRecord(state: .started, step: .welcome)
        #expect(OrbitOnboardingStartup.usesDirectWelcome(step: .welcome, record: nil))
        #expect(OrbitOnboardingStartup.usesDirectWelcome(step: .welcome, record: marker))
        var previous = OrbitOnboardingFlow(sources: [], syncAvailability: .unavailable)
        previous.importChoice = .browser(sourceID: "test", profileDirectory: nil)
        #expect(!OrbitOnboardingStartup.usesDirectWelcome(step: .welcome, record: previous.record(.started)))
        for step in BrowserOnboardingRecord.Step.allCases where step != .welcome {
            let draft = BrowserOnboardingRecord(state: .started, step: step)
            let direct = OrbitOnboardingStartup.usesDirectWelcome(step: step, record: draft)
            #expect(direct == false, "Unexpected direct welcome for \(step)")
        }
    }

    @Test("A link received on the welcome opens without a competing blank tab or search overlay")
    func externalURL() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("circa-welcome-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let environment = PreviewEnvironment()
        try await environment.settings.store.setOpensExternalLinksInQuickWindow(false)
        await environment.settings.refresh()
        let app = OrbitApplication(environment: environment, externalURLStartupComplete: false, windowPresenter: { _, _ in })
        defer { app.windows.shutdown() }
        let welcome = OrbitWelcomeWindowController { controller in
            app.completeOnboarding(.init(state: .completed, step: .finish), controller: controller, dataDirectory: directory)
        }
        app.onboarding = welcome
        app.windows.newWindow()
        app.finishExternalURLStartup()
        await app.windows.waitForPendingCommands()
        let browser = try #require(app.heldOnboardingWindows.first)
        let url = try #require(URL(string: "https://synthetic.invalid/#welcome"))
        app.application(NSApp, open: [url])
        #expect(app.pendingExternalURLs == [url] && browser.session.snapshot?.tabs.isEmpty == true)
        _ = welcome.welcome.skip.accessibilityPerformPress()
        var launch = browser.launchNewTab
        let wouldPresent = launch.shouldPresent(isKeyWindow: true, isApplicationActive: true)
        #expect(!wouldPresent)
        await app.windows.waitForPendingCommands()
        await browser.session.waitForPendingCommands()
        #expect(app.pendingExternalURLs.isEmpty && !browser.palette.isPresented)
        #expect(browser.session.snapshot?.tabs.map(\.url) == [url])
    }

    @Test("The first Space is neutral in both appearances and respects explicit icon preferences")
    func firstSpace() async throws {
        let environment = PreviewEnvironment()
        let (id, profile) = try await environment.initialContext.value
        try await environment.store.setSpaceTheme(OrbitOnboardingFirstSpace.neutral, for: id, profileID: profile)
        let controller = try await environment.makeWindow(id: UUID(), opensInitialTab: false)
        defer { controller.window?.close() }
        await controller.session.waitForPendingCommands()
        let space = try #require(controller.session.catalog?.spaces.first)
        let stored = try #require(space.theme)
        let rendered = OrbitSpaceThemes.rendered(stored)
        #expect(rendered.mode == .automatic && rendered.textureIntensity == 0)
        #expect(stored.light.stops == [BrowserThemeColor(hex: 0xEAEAE9)])
        #expect(stored.dark.stops == [BrowserThemeColor(hex: 0x282828)])
        #expect(controller.sidebar.usesDefaultMark(space))
        try await environment.settings.store.updateSpace(id) { $0.iconSelection = .grapheme("⭐️") }
        await environment.settings.refresh()
        controller.settingsPreferences?.renderIcons(in: controller)
        #expect(!controller.sidebar.page.usesDefaultMark)
        #expect(controller.sidebar.page.iconSelection == .grapheme("⭐️"))
        try await environment.settings.store.updateSpace(id) { $0.iconSelection = .none }
        await environment.settings.refresh()
        controller.settingsPreferences?.renderIcons(in: controller)
        #expect(!controller.sidebar.page.usesDefaultMark && controller.sidebar.page.iconButton.isHidden)
    }
}
}
