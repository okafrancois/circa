import AppKit
import BrowserCore
import Testing
@testable import Orbit

extension NativeWebKitTests {
@Suite(.serialized) @MainActor
struct FirstSpaceSetupTests {
    @Test("The eight shortcuts have local artwork and only explicit choices become favorites")
    func suggestions() throws {
        let model = OrbitSetupModel(ai: OrbitAIService(startsPrograms: false), synthetic: true)
        #expect(model.sites.map(\.title) == ["YouTube", "Google", "Gmail", "Slack", "GitHub", "Figma", "Google Calendar", "Spotify"])
        #expect(model.selected.isEmpty)
        for site in model.sites {
            #expect(OrbitSetupArt.icon(site).size.width > 0)
        }
        #expect(OrbitSetupArt.landscape.size.width > 0)
        for i in [3, 0, 7, 3, 6, 42] { model.togglePin(i) }
        #expect(model.selected.map(\.url.host) == ["www.youtube.com", "open.spotify.com", "calendar.google.com"])
        #expect(model.selected.allSatisfy { $0.selected })
        #expect([6, 7, 17, 18, 20, 21].map { OrbitSetupArt.sky(hour: $0) } == ["night", "day", "day", "dusk", "dusk", "night"])
    }

    @Test("Setup favorites stay in the intended profile and retrying does not duplicate them")
    func scope() async throws {
        let store = BrowserStore()
        let personal = await store.createProfile(name: "Profile 1")
        let other = await store.createProfile(name: "Profile 2")
        _ = try await store.createSpace(name: "Personal", profileID: personal)
        _ = try await store.createSpace(name: "Other", profileID: other)
        for _ in 0..<2 { try await store.addOnboardingFavourites(BrowserOnboardingFavourite.starter, in: personal) }
        let doc = await store.sessionDocument()
        try doc.validate()
        #expect(doc.windows.isEmpty)
        #expect(doc.organization.favorites.flatMap(\.items).count == 3)
        for space in await store.catalogSnapshot().spaces {
            let window = try await store.createWindow(activeSpaceID: space.id)
            let snapshot = try await store.organizationSnapshot(from: store.captureContext(in: window))
            #expect(snapshot.favorites.count == (space.profileID == personal ? 3 : 0))
            try await store.closeWindow(window)
        }
    }

    @Test("Back and Later discard AI and CLI choices, including permission and helper changes")
    func optIn() async {
        let model = OrbitSetupModel(ai: OrbitAIService(startsPrograms: false), synthetic: true)
        model.configure()
        model.choices.provider = .codex
        #expect(!model.choices.tools.control && !model.choices.tools.install)
        model.setControl(true)
        #expect(model.confirming && !model.choices.tools.control)
        model.authorize()
        #expect(model.choices.tools.install && model.choices.tools.control)
        model.setControl(false)
        #expect(!model.choices.tools.install && !model.choices.tools.control)
        model.back()
        #expect(model.page == .demo && !model.choices.hasChanges)
        model.configure()
        model.choices.provider = .claudeCode
        model.setControl(true)
        model.authorize()
        model.togglePin(2)
        var calls = 0
        model.apply = { record, choices in
            calls += 1
            #expect(!choices.hasChanges && !choices.tools.control)
            #expect(record.favourites?.first?.title == "Gmail")
        }
        model.finish()
        model.finish()
        for _ in 0..<20 where calls == 0 { await Task.yield() }
        #expect(calls == 1)
    }

    @Test("The chosen source, sync preference and provider reach the final action without a second prompt")
    func accepted() async throws {
        let model = OrbitSetupModel(ai: OrbitAIService(startsPrograms: false), synthetic: true)
        let source = OrbitOnboardingSource(id: "fixture", name: "Fixture", bundleIdentifier: nil,
                                          profiles: [.init(directory: "test", name: "Test")])
        model.select(source)
        model.syncAvailability = .available
        model.sync = true
        model.configure()
        model.choices.provider = .claudeCode
        model.choices.readPage = false
        model.choices.helpers.askInFind = false
        model.setControl(true)
        model.authorize()
        var received = false
        model.apply = { record, choices in
            #expect(record.importChoice == source.choice(profile: "test") && record.syncChoice == true)
            #expect(choices.provider == .claudeCode && !choices.readPage && !choices.helpers.askInFind)
            #expect(choices.tools.control && choices.tools.install)
            received = true
        }
        model.finish(includeAI: true)
        for _ in 0..<20 where !received { await Task.yield() }
        #expect(received)
        let defaults = OrbitApplication.setupDefaults(.claudeCode, statuses: [:])
        #expect(defaults.count == 3 && defaults.values.allSatisfy { $0.provider == .claudeCode })
        #expect(OrbitApplication.setupDefaults(.onDevice, statuses: [:]).keys.sorted(by: { $0.rawValue < $1.rawValue }) == [.quick])
    }
}
}
