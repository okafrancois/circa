import AppKit
@testable import BrowserCore
import BrowserEngine
import Foundation
import Testing
@testable import Orbit

private final class ProductIconProtocol: URLProtocol, @unchecked Sendable {
    final class State: @unchecked Sendable {
        let lock = NSLock()
        var image = Data()
        var succeeds = true
        var urls: [URL] = []
        var pause = false
        var waiting: ProductIconProtocol?
    }
    static let state = State()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if Self.state.lock.withLock({
            guard Self.state.pause else { return false }
            Self.state.waiting = self
            return true
        }) { return }
        respond()
    }
    func respond() {
        guard let url = request.url else { return }
        let (image, succeeds) = Self.state.lock.withLock {
            Self.state.urls.append(url)
            return (Self.state.image, Self.state.succeeds)
        }
        let product = url.path == "/favicon.ico" && url.host == "mail.google.com"
            || url.path.hasSuffix("/calendar_31.ico")
        let home = url.path == "/"
        let final = home ? URL(string: "https://accounts.google.com/signin")! : url
        let html = Data("<link rel='icon' href='https://accounts.google.com/generic.png'>".utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: final, statusCode: home || product && succeeds ? 200 : 404,
            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: product && succeeds ? image : html)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized) @MainActor
struct FavoriteProductIconTests {
    private func store(succeeds: Bool) throws -> FavoriteIconStore {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let bytes = try #require(bitmap.bitmapData)
        bytes.initialize(repeating: 255, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        ProductIconProtocol.state.lock.withLock {
            ProductIconProtocol.state.image = png
            ProductIconProtocol.state.succeeds = succeeds
            ProductIconProtocol.state.urls = []
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProductIconProtocol.self]
        return FavoriteIconStore(configuration: configuration)
    }

    @Test("Signed-out product homes resolve their own icon before requesting sign-in HTML",
          arguments: ["https://mail.google.com/", "https://gmail.com/", "https://calendar.google.com/"])
    func productIcon(home: String) async throws {
        let store = try store(succeeds: true), url = try #require(URL(string: home))
        let image = try #require(await store.image(profile: ProfileID(), home: url))
        #expect(image.sourceURL.host != "accounts.google.com")
        let requests = ProductIconProtocol.state.lock.withLock { ProductIconProtocol.state.urls }
        #expect(requests.count == 1)
        #expect(requests[0].path != "/")
        #expect(FavoriteIconStore.decode(image.png, source: image.sourceURL) != nil)
    }

    @Test("Missing product artwork never borrows the sign-in host's generic icon")
    func missingProduct() async throws {
        let store = try store(succeeds: false)
        #expect(await store.image(profile: ProfileID(), home: URL(string: "https://calendar.google.com/")!) == nil)
        let requests = ProductIconProtocol.state.lock.withLock { ProductIconProtocol.state.urls }
        #expect(!requests.contains { $0.host == "accounts.google.com" })
    }
}

extension FavoriteProductIconTests {
    @Test("Jira and Confluence keep separate pixels in memory and after a cold start")
    func separateTenantIcons() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = FavoriteIconStore(directory: directory)
        let profile = ProfileID()
        let root = URL(string: "https://team.atlassian.net/")!
        let wiki = root.appendingPathComponent("wiki/spaces/demo")
        let jira = root.appendingPathComponent("jira/software/projects/demo")
        let issue = root.appendingPathComponent("browse/demo-1")
        let first = try #require(BrowserFaviconImage(sourceURL: wiki, png: NativeWebKitTests.NativeFaviconReceiptTests.png(8)))
        let second = try #require(BrowserFaviconImage(sourceURL: jira, png: NativeWebKitTests.NativeFaviconReceiptTests.png(16)))
        await disk.put(second, profile: profile, home: root)
        #expect(await disk.cachedImage(profile: profile, home: wiki) == nil)
        await disk.put(first, profile: profile, home: wiki)
        await disk.put(second, profile: profile, home: jira)
        let reopened = FavoriteIconStore(directory: directory)
        #expect(await reopened.cachedImage(profile: profile, home: wiki)?.png == first.png)
        #expect(await reopened.cachedImage(profile: profile, home: issue)?.png == second.png)
        let memory = SidebarIconMemoryCache(store: reopened)
        let wikiIcon = try #require(memory.image(profile: profile, home: wiki))
        let issueIcon = try #require(memory.image(profile: profile, home: issue))
        #expect(wikiIcon !== issueIcon)
        #expect(memory.image(profile: profile, home: jira) === issueIcon)
        #expect(memory.image(profile: profile, home: wiki.appendingPathComponent("another")) === wikiIcon)
        #expect(!FavoriteIconStore.acceptsIcon(root.appendingPathComponent("favicon.ico"), home: wiki))
        #expect(!FavoriteIconStore.acceptsIcon(jira.appendingPathComponent("favicon.png"), home: wiki))
    }

    @Test("Anonymous discovery sends only the product root and never retries the tenant favicon")
    func tenantDiscovery() async throws {
        let store = try store(succeeds: true)
        let home = URL(string: "https://team.atlassian.net/wiki/spaces/demo?key=private#anchor")!
        #expect(await store.image(profile: ProfileID(), home: home) == nil)
        let requests = ProductIconProtocol.state.lock.withLock { ProductIconProtocol.state.urls }
        #expect(requests.map(\.absoluteString) == ["https://team.atlassian.net/wiki/"])
    }

    @Test("Sign-in landings and in-tab product changes cannot replace a favorite's home image",
          arguments: [
            ["https://mail.google.com/mail/u/0/", "https://accounts.google.com/signin"],
            ["https://team.atlassian.net/wiki/spaces/demo", "https://team.atlassian.net/jira/projects/demo"]
          ])
    func redirectDoesNotReplaceFavorite(urls: [String]) async throws {
        let surface = SwitcherSnapshotSurface()
        defer { surface.dispose() }
        let home = URL(string: urls[0])!, away = URL(string: urls[1])!
        let icon = URL(string: "https://cdn.example.test/home.png")!
        let pipeline = FavoriteIconPipeline<SwitcherSnapshotSurface>()
        let image = NSImage(size: .init(width: 16, height: 16))
        var calls = 0
        pipeline.resolve = { _, _ in calls += 1; return image }
        var tab = BrowserOrganizationTabItem(id: TabID(), section: .favorites(surface.profileID), url: home,
            pinnedURL: home, pageTitle: nil, customTitle: nil, occurrenceID: nil,
            isLoadedInThisWindow: true, isSelected: false, isOpenInAnotherWindow: false)
        surface.navigationState = BrowserNavigationState(url: home, committedURL: home, faviconURL: icon)
        _ = pipeline.image(for: tab, surface: surface, isOwned: { _ in true })
        for _ in 0..<100 where calls == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(calls == 1)
        tab.pinnedLandingURL = away
        surface.navigationState = BrowserNavigationState(url: away, committedURL: away,
            faviconURL: URL(string: "https://cdn.example.test/other.png")!)
        #expect(pipeline.image(for: tab, surface: surface, isOwned: { _ in true }) === image)
        for _ in 0..<20 { await Task.yield() }
        #expect(calls == 1)
        pipeline.clear()
        #expect(pipeline.image(for: tab, surface: nil, isOwned: { _ in false }) === image)
    }
}

extension FavoriteProductIconTests {
    @Test("Late anonymous discovery cannot replace live mail pixels in a dormant tile")
    func lateDiscovery() async throws {
        let store = try store(succeeds: true)
        let state = ProductIconProtocol.state
        state.lock.withLock { state.pause = true }
        defer { state.lock.withLock { state.pause = false; state.waiting = nil } }
        let surface = SwitcherSnapshotSurface()
        defer { surface.dispose() }
        let home = URL(string: "https://mail.google.com/mail/u/0/")!
        let profile = surface.profileID
        let tab = BrowserOrganizationTabItem(id: TabID(), section: .favorites(profile), url: home,
            pinnedURL: home, pageTitle: nil, customTitle: nil, occurrenceID: nil,
            isLoadedInThisWindow: true, isSelected: false, isOpenInAnotherWindow: false)
        let pipeline = FavoriteIconPipeline<SwitcherSnapshotSurface>()
        pipeline.store = store
        _ = pipeline.image(for: tab, surface: nil, isOwned: { _ in false })
        for _ in 0..<200 where state.lock.withLock({ state.waiting == nil }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        let waiting = state.lock.withLock { state.waiting }
        let pending = try #require(waiting)
        let source = URL(string: "https://cdn.example.test/mail.png")!
        let png = NativeWebKitTests.NativeFaviconReceiptTests.png(12)
        surface.navigationState = BrowserNavigationState(url: home, committedURL: home, faviconURL: source)
        surface.navigationState.faviconImage = BrowserFaviconImage(sourceURL: source, png: png)
        var changes = 0
        pipeline.onChange = { changes += 1 }
        _ = pipeline.image(for: tab, surface: surface, isOwned: { _ in true })
        for _ in 0..<200 where changes == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let live = pipeline.image(for: tab, surface: surface, isOwned: { _ in true })
        pending.respond()
        for _ in 0..<200 {
            if await store.cacheStatistics["pending"] == 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await store.cacheStatistics["pending"] == 0)
        #expect(await store.cachedImage(profile: profile, home: home)?.png == png)
        #expect(changes == 1)
        #expect(pipeline.memoryCache.image(profile: profile, home: home) === live)
        pipeline.clear()
        #expect(pipeline.image(for: tab, surface: nil, isOwned: { _ in false }) === live)
    }

    @Test("An offline mail favorite displays its bundled artwork immediately and ignores generic Google metadata")
    func coldMail() throws {
        let home = URL(string: "https://mail.google.com/mail/u/0/")!
        let profile = ProfileID()
        let tab = BrowserOrganizationTabItem(id: TabID(), section: .favorites(profile), url: home,
            pinnedURL: home, pageTitle: nil, customTitle: nil, occurrenceID: nil,
            isLoadedInThisWindow: false, isSelected: false, isOpenInAnotherWindow: false)
        let pipeline = FavoriteIconPipeline<SwitcherSnapshotSurface>()
        let initial = pipeline.image(for: tab, surface: nil, isOwned: { _ in false })
        let image = try #require(initial)
        #expect(image.isValid)
        #expect(!FavoriteIconStore.acceptsIcon(URL(string: "https://www.google.com/favicon.ico")!, home: home))
        #expect(FavoriteIconStore.acceptsIcon(URL(string: "https://mail.google.com/favicon.ico")!, home: home))
    }
}
