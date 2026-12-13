import BrowserCore
import BrowserShell
import Foundation
import Testing

@MainActor
private final class BackgroundSpaceSurface: BrowserSurface {
    let profileID: ProfileID
    let initialURL: URL
    var currentURL: URL?
    var startedURLs: [URL] = []
    var disposalCount = 0

    init(profileID: ProfileID, url: URL) {
        self.profileID = profileID
        initialURL = url
    }

    func dispose() { disposalCount += 1 }
}

private struct BackgroundSpaceFixture: Sendable {
    let store: BrowserStore
    let profileA: ProfileID
    let profileB: ProfileID
    let personal: SpaceID
    let work: SpaceID
    let windowID: WindowID
    let activeTab: TabOccurrenceID
    let sleepingWorkTab: TabOccurrenceID
}

private let sleepingWorkURL = URL(string: "https://background-space.test/work/sleeping")!

private func backgroundSpaceFixture() async throws -> BackgroundSpaceFixture {
    let store = BrowserStore()
    let profileA = await store.createProfile(name: "Synthetic A")
    let profileB = await store.createProfile(name: "Synthetic B")
    let personal = try await store.createSpace(name: "Personal", profileID: profileA)
    let work = try await store.createSpace(name: "Work", profileID: profileB)
    let window = try await store.createWindow(activeSpaceID: work)
    let sleeping = try await store.openTab(url: sleepingWorkURL, from: store.captureContext(in: window), activate: true)
    try await store.activateSpace(personal, in: window)
    let active = try await store.openTab(url: URL(string: "https://background-space.test/personal/active")!,
                                         from: store.captureContext(in: window), activate: true)
    return BackgroundSpaceFixture(store: store, profileA: profileA, profileB: profileB, personal: personal, work: work,
                                  windowID: window, activeTab: active, sleepingWorkTab: sleeping)
}

/// Records every surface and every state the window publishes, to prove the visible Space and
/// selection never move.
@MainActor
private final class BackgroundSpaceHarness {
    let fixture: BackgroundSpaceFixture
    var surfaces: [BackgroundSpaceSurface] = []
    var published: [(SpaceID?, TabOccurrenceID?)] = []
    var errors: [any Error] = []
    let session: BrowserWindowSession<BackgroundSpaceSurface>

    init(_ fixture: BackgroundSpaceFixture) {
        self.fixture = fixture
        var made: (BackgroundSpaceSurface) -> Void = { _ in }
        session = BrowserWindowSession(store: fixture.store, restoringWindowID: fixture.windowID, makeSurface: { profile, url in
            let surface = BackgroundSpaceSurface(profileID: profile, url: url)
            made(surface)
            return surface
        }, startSurface: { surface, url in
            surface.startedURLs.append(url)
            surface.currentURL = url
        })
        made = { [unowned self] in surfaces.append($0) }
        session.surfaceLoadingPolicy = .visibleOnly
        session.onError = { [unowned self] in errors.append($0) }
        session.onChange = { [unowned self] in
            published.append((session.snapshot?.activeSpaceID, session.snapshot?.selectedOccurrenceID))
        }
    }

    func settle() async {
        await session.waitForPendingCommands()
        published.removeAll()
    }

    /// The window never published another Space or selection, and the model agrees.
    func expectUndisturbed() async throws {
        #expect(published.allSatisfy { $0.0 == fixture.personal && $0.1 == fixture.activeTab })
        #expect(session.snapshot?.activeSpaceID == fixture.personal)
        #expect(session.snapshot?.selectedOccurrenceID == fixture.activeTab)
        #expect(session.selectedSurface?.profileID == fixture.profileA)
        let context = try await fixture.store.captureContext(in: fixture.windowID)
        #expect(context.spaceID == fixture.personal && context.selectedOccurrenceID == fixture.activeTab)
        #expect(errors.isEmpty)
    }
}

@Suite("Command-line control in inactive Spaces")
@MainActor
struct CLIControlBackgroundSpaceTests {
    @Test("A background open in another Space gets a live surface in that Space's profile without a Space switch")
    func opensInInactiveSpaceSilently() async throws {
        let harness = BackgroundSpaceHarness(try await backgroundSpaceFixture())
        let f = harness.fixture, session = harness.session
        await harness.settle()
        #expect(session.surface(for: f.sleepingWorkTab) == nil)
        let url = URL(string: "https://background-space.test/work/opened")!

        let tab = try #require(await session.openTabForControl(url: url, spaceID: f.work, activate: false).value)
        await session.waitForPendingCommands()

        #expect(tab.spaceID == f.work && tab.url == url)
        #expect(session.spaceID(for: tab.occurrenceID) == f.work)
        let surface = try #require(session.surface(for: tab.occurrenceID))
        #expect(surface.profileID == f.profileB)
        #expect(surface.startedURLs == [url])
        #expect(session.ownedSurfaces.contains { $0 === surface })
        try await harness.expectUndisturbed()

        // Showing Work later keeps the same live surface instead of creating another one.
        session.activateSpace(f.work)
        session.selectTab(tab.id)
        await session.waitForPendingCommands()
        #expect(session.selectedSurface === surface)
        #expect(harness.surfaces.filter { $0.initialURL == url }.count == 1)
    }

    @Test("A background open in the visible Space keeps the selected tab")
    func opensInActiveSpaceInBackground() async throws {
        let harness = BackgroundSpaceHarness(try await backgroundSpaceFixture())
        let f = harness.fixture, session = harness.session
        await harness.settle()
        let url = URL(string: "https://background-space.test/personal/opened")!

        let tab = try #require(await session.openTabForControl(url: url, spaceID: nil, activate: false).value)
        await session.waitForPendingCommands()

        #expect(tab.spaceID == f.personal)
        #expect(session.surface(for: tab.occurrenceID)?.profileID == f.profileA)
        try await harness.expectUndisturbed()
    }

    @Test("A CLI viewport is applied once to the new background surface before navigation", arguments: [false, true])
    func backgroundSetupBeforeNavigation(inactive: Bool) async throws {
        let harness = BackgroundSpaceHarness(try await backgroundSpaceFixture())
        await harness.settle()
        let url = URL(string: "https://background-space.test/startup")!
        var prepared: [BackgroundSpaceSurface] = []
        let opening = harness.session.openTabForControl(url: url, spaceID: inactive ? harness.fixture.work : nil, activate: false) { surface in
            #expect(surface.startedURLs.isEmpty)
            prepared.append(surface)
        }
        let tab = try #require(await opening.value)
        let surface = try #require(harness.session.surface(for: tab.occurrenceID))
        #expect(prepared.count == 1 && prepared.first === surface)
        #expect(surface.startedURLs == [url])
        try await harness.expectUndisturbed()
    }

    @Test("A foreground open shows the target Space and selects the new tab")
    func foregroundOpenSwitches() async throws {
        let harness = BackgroundSpaceHarness(try await backgroundSpaceFixture())
        let f = harness.fixture, session = harness.session
        await harness.settle()
        let url = URL(string: "https://background-space.test/work/foreground")!

        let tab = try #require(await session.openTabForControl(url: url, spaceID: f.work, activate: true).value)
        await session.waitForPendingCommands()

        #expect(session.snapshot?.activeSpaceID == f.work)
        #expect(session.snapshot?.selectedOccurrenceID == tab.occurrenceID)
        #expect(session.selectedSurface?.profileID == f.profileB)
    }

    @Test("A sleeping tab in another Space is materialized in that Space's profile without a Space switch")
    func materializesInInactiveSpaceSilently() async throws {
        let harness = BackgroundSpaceHarness(try await backgroundSpaceFixture())
        let f = harness.fixture, session = harness.session
        await harness.settle()

        let surface = try #require(await session.materializeSurfaceForControl(
            occurrenceID: f.sleepingWorkTab, spaceID: f.work, url: sleepingWorkURL))
        await session.waitForPendingCommands()

        #expect(surface.profileID == f.profileB)
        #expect(surface.startedURLs == [sleepingWorkURL])
        #expect(session.surface(for: f.sleepingWorkTab) === surface)
        try await harness.expectUndisturbed()

        // A live tab is returned as is.
        let again = await session.materializeSurfaceForControl(
            occurrenceID: f.sleepingWorkTab, spaceID: f.work, url: sleepingWorkURL)
        #expect(again === surface && surface.startedURLs.count == 1)
    }

    @Test("Materializing refuses an occurrence named with the wrong Space")
    func materializeChecksSpace() async throws {
        let harness = BackgroundSpaceHarness(try await backgroundSpaceFixture())
        let f = harness.fixture, session = harness.session
        await harness.settle()
        let surface = await session.materializeSurfaceForControl(
            occurrenceID: f.sleepingWorkTab, spaceID: f.personal, url: sleepingWorkURL)
        #expect(surface == nil)
        #expect(session.surface(for: f.sleepingWorkTab) == nil)
    }

    @Test("A sleeping tab in another Space closes without a Space switch")
    func closesSleepingTabInInactiveSpace() async throws {
        let harness = BackgroundSpaceHarness(try await backgroundSpaceFixture())
        let f = harness.fixture, session = harness.session
        await harness.settle()
        let tabID = try #require(session.tabID(for: f.sleepingWorkTab))

        let closed = await session.closeTabForControl(tabID: tabID, occurrenceID: f.sleepingWorkTab, spaceID: f.work).value
        await session.waitForPendingCommands()

        #expect(closed)
        #expect(session.spaceID(for: f.sleepingWorkTab) == nil)
        try await harness.expectUndisturbed()
    }

    @Test("A live tab in another Space closes and disposes its surface without a Space switch")
    func closesLiveTabInInactiveSpace() async throws {
        let harness = BackgroundSpaceHarness(try await backgroundSpaceFixture())
        let f = harness.fixture, session = harness.session
        await harness.settle()
        let url = URL(string: "https://background-space.test/work/live")!
        let tab = try #require(await session.openTabForControl(url: url, spaceID: f.work, activate: false).value)
        await session.waitForPendingCommands()
        let surface = try #require(session.surface(for: tab.occurrenceID))

        let closed = await session.closeTabForControl(tabID: tab.id, occurrenceID: tab.occurrenceID, spaceID: f.work).value
        await session.waitForPendingCommands()

        #expect(closed)
        #expect(session.surface(for: tab.occurrenceID) == nil)
        #expect(surface.disposalCount == 1)
        try await harness.expectUndisturbed()
    }

    @Test("Commands cancelled before their turn change nothing, in any Space")
    func cancelledCommandsDoNothing() async throws {
        let harness = BackgroundSpaceHarness(try await backgroundSpaceFixture())
        let f = harness.fixture, session = harness.session
        await harness.settle()
        let url = URL(string: "https://background-space.test/work/live")!
        let live = try #require(await session.openTabForControl(url: url, spaceID: f.work, activate: false).value)
        await session.waitForPendingCommands()
        let sleeping = try #require(session.tabID(for: f.sleepingWorkTab))
        let before = await f.store.sessionDocument().tabs.map(\.id)

        let closeLive = session.closeTabForControl(tabID: live.id, occurrenceID: live.occurrenceID, spaceID: f.work)
        let closeSleeping = session.closeTabForControl(tabID: sleeping, occurrenceID: f.sleepingWorkTab, spaceID: f.work)
        let openHere = session.openTabForControl(url: url, spaceID: nil, activate: false)
        let openThere = session.openTabForControl(url: url, spaceID: f.work, activate: true)
        closeLive.cancel(); closeSleeping.cancel(); openHere.cancel(); openThere.cancel()
        #expect(await closeLive.value == false)
        #expect(await closeSleeping.value == false)
        #expect(await openHere.value == nil)
        #expect(await openThere.value == nil)
        // A cancelled caller reaches the commands it queues and waits for.
        let caller = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await session.showForControl(spaceID: f.work, tabID: sleeping)
            return await session.materializeSurfaceForControl(occurrenceID: f.sleepingWorkTab, spaceID: f.work, url: sleepingWorkURL)
        }
        #expect(await caller.value == nil)
        await session.waitForPendingCommands()

        #expect(await f.store.sessionDocument().tabs.map(\.id) == before)
        #expect(session.surface(for: live.occurrenceID) != nil && session.surface(for: f.sleepingWorkTab) == nil)
        try await harness.expectUndisturbed()
    }

    @Test("Showing a tab for control switches the Space and selects the tab")
    func showsForControl() async throws {
        let harness = BackgroundSpaceHarness(try await backgroundSpaceFixture())
        let f = harness.fixture, session = harness.session
        await harness.settle()
        await session.showForControl(spaceID: f.work, tabID: try #require(session.tabID(for: f.sleepingWorkTab)))
        await session.waitForPendingCommands()
        #expect(session.snapshot?.activeSpaceID == f.work)
        #expect(session.snapshot?.selectedOccurrenceID == f.sleepingWorkTab)
    }
}
