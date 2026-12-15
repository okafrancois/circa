import AppKit
import BrowserCore
import BrowserEngine
import Foundation
import Testing
@testable import Orbit

/// EXT-OUTCOME-R1: tabs an engine creates by itself (an extension's `chrome.tabs.create`, an
/// options page opened in a tab) become ordinary tabs of the window whose native browser holds
/// them, recorded after the selected tab of that profile; foreground ones are selected. Never
/// adopted into another profile, a closing window or a window that removed its handler.
extension NativeWebKitTests {
@Suite(.serialized)
@MainActor
struct EngineTabAdoptionTests {
    private let page = URL(string: "chrome-extension://abcdefghijklmnopabcdefghijklmnop/onboarding.html")!

    private func window() async throws -> (BrowserEnvironment<PeekSyntheticEngine>, BrowserWindowController<PeekSyntheticEngine>,
                                           PeekSyntheticEngine, PeekSyntheticSurface) {
        let engine = PeekSyntheticEngine()
        engine.capabilities.insert(.extensionDocuments)
        let environment = BrowserEnvironment(engine: engine)
        let controller = try await environment.makeWindow()
        controller.submitAddress("https://example.test/")
        await controller.session.waitForPendingCommands()
        let tab = try #require(controller.session.selectedSurface)
        return (environment, controller, engine, tab)
    }

    @Test("A foreground engine tab is recorded in the window and selected; a background one is not")
    func adoptsForegroundAndBackground() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let (_, controller, engine, tab) = try await window()
        defer { controller.window?.close() }
        let windowID = try #require(controller.session.snapshot?.id)
        #expect(engine.tabAdoption[windowID] != nil, "the window registers its handler with its engine window")

        let foreground = try #require(engine.createEngineTab(in: windowID, url: page, profileID: tab.profileID, foreground: true))
        await controller.session.waitForPendingCommands()
        #expect(controller.session.occurrenceID(for: foreground) != nil)
        #expect(controller.session.selectedSurface === foreground)
        #expect(foreground.currentURL == page && foreground.profileID == tab.profileID)

        let background = try #require(engine.createEngineTab(in: windowID, url: URL(string: "https://example.test/welcome")!,
                                                              profileID: tab.profileID, foreground: false))
        await controller.session.waitForPendingCommands()
        #expect(controller.session.occurrenceID(for: background) != nil)
        #expect(controller.session.selectedSurface === foreground, "a background engine tab never takes the selection")
    }

    @Test("Repeated extension requests do not create more tabs or steal focus from the document")
    func repeatedExtensionTab() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let (_, controller, engine, source) = try await window()
        defer { controller.window?.close() }
        let id = try #require(controller.session.snapshot?.id)
        let panel = try #require(engine.createEngineTab(in: id, url: page, profileID: source.profileID, foreground: false))
        let count = engine.surfaces.count
        // A second offer can arrive before the first adoption has reached the store.
        #expect(engine.createEngineTab(in: id, url: page, profileID: source.profileID, foreground: true) == nil)
        await controller.session.waitForPendingCommands()
        #expect(engine.createEngineTab(in: id, url: page, profileID: source.profileID, foreground: false) == nil)
        #expect(engine.surfaces.count == count)
        #expect(controller.session.selectedSurface === source)
        #expect(controller.session.occurrenceID(for: panel) != nil)
        panel.requestClose()
        // Closing a native creation awaits its adoption before enqueueing the close.
        for _ in 0..<20 where !panel.isDisposed {
            await Task.yield()
            await controller.session.waitForPendingCommands()
        }
        try #require(panel.isDisposed)
        #expect(engine.createEngineTab(in: id, url: page, profileID: source.profileID, foreground: true) != nil)
        await controller.session.waitForPendingCommands()
    }

    @Test("A burst of viewer URLs is limited separately from other pages and normal links")
    func extensionViewerBurst() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let (_, controller, engine, source) = try await window()
        defer { controller.window?.close() }
        let id = try #require(controller.session.snapshot?.id)
        func open(_ url: URL) -> PeekSyntheticSurface? {
            engine.createEngineTab(in: id, url: url, profileID: source.profileID, foreground: false)
        }
        for index in 0..<8 {
            let url = page.appending(queryItems: [URLQueryItem(name: "item", value: String(index))])
            #expect((open(url) != nil) == (index < 3))
        }
        #expect(open(page.deletingLastPathComponent().appendingPathComponent("options.html")) != nil)
        #expect(open(URL(string: "chrome-extension://bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/onboarding.html")!) != nil)
        for _ in 0..<4 { #expect(open(URL(string: "https://example.test/")!) != nil) }
        await controller.session.waitForPendingCommands()
        #expect(source.openNewTarget(page, userGesture: true) != nil)
        await controller.session.waitForPendingCommands()
    }

    @Test("An extension retry extends the quiet period only within the original profile and Space")
    func extensionRetryScope() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let (_, controller, _, surface) = try await window()
        defer { controller.window?.close() }
        let space = SpaceID()
        func target(_ profile: ProfileID, _ space: SpaceID) throws -> ExtensionTabOpenings.Destination {
            try #require(ExtensionTabOpenings.Destination(
                BrowserEngineTabRequest(url: page, profileID: profile, isForeground: true), space: space))
        }
        var openings = ExtensionTabOpenings()
        let start = ContinuousClock.now
        let first = try target(surface.profileID, space)
        let otherSpace = try target(surface.profileID, SpaceID())
        let otherProfile = try target(ProfileID(), space)
        openings.record(first, surface: surface, now: start)
        func suppressed(_ target: ExtensionTabOpenings.Destination, after seconds: Int) -> Bool {
            openings.suppresses(target, now: start + .seconds(seconds))
        }
        #expect(!suppressed(otherSpace, after: 0))
        #expect(!suppressed(otherProfile, after: 0))
        #expect(suppressed(first, after: 9))
        #expect(suppressed(first, after: 11))
        #expect(!suppressed(first, after: 21))
    }

    @Test("An engine tab offered without an address adopts its later committed URL")
    func adoptsLateAddress() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let (_, controller, engine, source) = try await window()
        defer { controller.session.close(); controller.window?.close() }
        let id = try #require(controller.session.snapshot?.id)
        let clone = try #require(engine.createEngineTab(in: id, url: nil, profileID: source.profileID, foreground: true))
        await controller.session.waitForPendingCommands()
        #expect(controller.session.occurrenceID(for: clone) != nil)
        #expect(clone.currentURL == nil)
        let restored = URL(string: "https://example.test/second")!
        clone.navigate(to: restored)
        for _ in 0..<20 { await controller.session.waitForPendingCommands(); await Task.yield() }
        #expect(controller.session.selectedSurface === clone)
        #expect(controller.session.organization?.selectedTab?.url == restored)
        #expect(controller.session.snapshot?.tabs.first { $0.occurrenceID == controller.session.snapshot?.selectedOccurrenceID }?.url == restored)
        #expect(controller.addressField.stringValue.contains("example.test"))
    }

    @Test("A native close removes Today tabs and unloads pinned and favorite entries")
    func nativeClosePreservesSavedEntries() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let (_, controller, _, first) = try await window()
        defer { controller.window?.close() }
        let today = try #require(controller.session.organization?.selectedTab?.id)
        first.requestClose()
        await controller.session.waitForPendingCommands()
        #expect(controller.session.occurrenceID(for: first) == nil)
        #expect(controller.session.organization?.tab(today) == nil)
        #expect(first.isDisposed)

        for favorite in [false, true] {
            controller.session.openTab(url: page)
            await controller.session.waitForPendingCommands()
            let id = try #require(controller.session.organization?.selectedTab?.id)
            if favorite { controller.session.addToFavorites([id]) }
            else { controller.session.pinTabs([id]) }
            await controller.session.waitForPendingCommands()
            let surface = try #require(controller.session.selectedSurface)
            surface.requestClose()
            await controller.session.waitForPendingCommands()
            let saved = try #require(controller.session.organization?.tab(id))
            #expect(!saved.isLoadedInThisWindow)
            #expect(controller.session.occurrenceID(for: surface) == nil)
            #expect(surface.isDisposed)
        }
    }

    @Test("Another profile, a closing window and a removed handler never adopt the tab")
    func refusesOtherProfileAndClosedWindows() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let (_, controller, engine, tab) = try await window()
        let windowID = try #require(controller.session.snapshot?.id)
        let count = engine.surfaces.count
        #expect(engine.createEngineTab(in: windowID, url: page, profileID: ProfileID(), foreground: true) == nil)
        #expect(engine.surfaces.count == count, "a refused tab gets no shell surface at all")
        #expect(controller.session.selectedSurface === tab)
        controller.window?.close()
        await controller.session.waitForPendingCommands()
        #expect(engine.createEngineTab(in: windowID, url: page, profileID: tab.profileID, foreground: true) == nil)
    }
}
}
