import AppKit
import BrowserCore
import BrowserEngine
import Darwin
import Foundation
import Testing
import WebKit
@testable import Orbit

@Suite("Command-line control server", .serialized)
@MainActor
struct CLIControlServerTests {
    // MARK: Fixtures

    private static func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("cctl-\(UUID().uuidString.prefix(8))", isDirectory: true)
    }

    private static func mode(_ path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode
    }

    private static func echoServer(_ root: URL, authorize: @escaping CLIControlSocketServer.Authorizer = { _ in true }) -> CLIControlSocketServer {
        CLIControlSocketServer(
            configuration: .init(locator: CLIControlSocketLocator(dataRoot: root), appVersion: "1.0", bundleID: "test.circa"),
            authorize: authorize,
            handle: { request in .success(id: request.id, result: .string(request.method)) })
    }

    // MARK: Socket lifecycle

    @Test("Start publishes a private socket and metadata; stop removes both")
    func socketLifecycle() throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = Self.echoServer(root)
        let locator = server.configuration.locator
        try server.start()
        let socketMode = try #require(Self.mode(locator.socketURL.path))
        #expect(socketMode & S_IFMT == S_IFSOCK)
        #expect(socketMode & 0o777 == 0o600)
        let metadataMode = try #require(Self.mode(locator.metadataURL.path))
        #expect(metadataMode & 0o777 == 0o600)
        let metadata = try CLIControlSocketLocator.readMetadata(at: locator.metadataURL)
        #expect(metadata == CLIControlMetadata(socket: locator.socketURL.path, pid: getpid(), appVersion: "1.0", bundleID: "test.circa"))
        // No temporary bind directory is left behind.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".cctl") }
        #expect(leftovers.isEmpty)

        let second = Self.echoServer(root)
        #expect(throws: CLIControlServerError.alreadyServing(locator.dataRoot.path)) { try second.start() }

        server.stop()
        #expect(Self.mode(locator.socketURL.path) == nil)
        #expect(Self.mode(locator.metadataURL.path) == nil)
        // The lock file stays: removing it would let two servers lock different files at one path.
        #expect(Self.mode(locator.lockURL.path) != nil)
        CLIControlSocketServer.cleanupStaleFiles(locator: locator)
        #expect(Self.mode(locator.lockURL.path) != nil)
        // The data root can be served again.
        try second.start()
        second.stop()
    }

    @Test("Stop leaves a file that replaced the socket in place")
    func replacedSocketSurvives() throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = Self.echoServer(root)
        try server.start()
        let path = server.configuration.locator.socketURL.path
        unlink(path)
        #expect(FileManager.default.createFile(atPath: path, contents: Data("foreign".utf8)))
        server.stop()
        #expect(FileManager.default.contents(atPath: path) == Data("foreign".utf8))
    }

    @Test("A non-socket file at the socket path is never replaced")
    func occupiedPathRefused() throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let server = Self.echoServer(root)
        let path = server.configuration.locator.socketURL.path
        #expect(FileManager.default.createFile(atPath: path, contents: Data("keep".utf8)))
        #expect(throws: CLIControlServerError.occupied(path)) { try server.start() }
        #expect(FileManager.default.contents(atPath: path) == Data("keep".utf8))
        #expect(Self.mode(server.configuration.locator.lockURL.path) != nil)
    }

    @Test("NDJSON requests get one response line each, malformed lines included")
    func framing() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = Self.echoServer(root)
        try server.start()
        defer { server.stop() }
        let client = try TestClient(path: server.configuration.locator.socketURL.path)
        let responses = try await client.exchange([
            Data(#"{"id":1,"method":"status"}"#.utf8), Data("not json".utf8), Data(#"{"id":"x","method":""}"#.utf8),
        ])
        #expect(responses[0] == .success(id: .int(1), result: "status"))
        #expect(responses[1].error?.knownCode == .invalidRequest)
        #expect(responses[2].id == .string("x"))
        #expect(responses[2].error?.knownCode == .invalidRequest)
    }

    @Test("A refused peer gets unauthorized and is disconnected")
    func refusedPeer() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = Self.echoServer(root, authorize: { peer in
            #expect(peer.uid == geteuid())
            #expect(peer.pid == getpid())
            return false
        })
        try server.start()
        defer { server.stop() }
        let client = try TestClient(path: server.configuration.locator.socketURL.path)
        let responses = try await client.exchange([Data(#"{"id":1,"method":"status"}"#.utf8)], expect: 1)
        #expect(responses.first?.error?.knownCode == .unauthorized)
        #expect(try await client.readsEOF())
    }

    // MARK: Router over the socket

    private static func makeApp() async throws -> OrbitApplication {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let app = OrbitApplication(environment: PreviewEnvironment(), windowPresenter: { _, _ in })
        app.windows.newWindow()
        await app.windows.waitForPendingCommands()
        let controller = try #require(app.windows.selectedWindow)
        await controller.session.waitForPendingCommands()
        return app
    }

    private static func call(_ client: TestClient, _ method: String, _ params: [String: CLIControlJSONValue]? = nil,
                             id: Int64 = 1) async throws -> CLIControlResponse {
        let line = try CLIControlWire.encodeLine(CLIControlRequest(id: .int(id), method: method, params: params))
        return try #require(try await client.exchange([line.dropLast()]).first)
    }

    @Test("v1 methods answer over the socket and never expose private windows")
    func rpcContract() async throws {
        let app = try await Self.makeApp()
        defer { app.windows.shutdown() }
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = CLIControlController(app: app, locator: CLIControlSocketLocator(dataRoot: root), appVersion: "9.9", bundleID: "test.circa")
        controller.settingChanged(true)
        defer { controller.detach() }
        #expect(controller.isRunning)
        let client = try TestClient(path: controller.locator.socketURL.path)

        let hello = try await Self.call(client, "hello", ["protocol": 1])
        #expect(hello.result?["app"] == "Circa")
        #expect(hello.result?["protocol"] == 1)
        #expect(hello.result?["minClientProtocol"] == 1)
        let unsupported = try await Self.call(client, "hello", ["protocol": 99])
        #expect(unsupported.error?.knownCode == .unsupportedProtocol)

        let methods = try await Self.call(client, "methods")
        let catalog = try #require(methods.result?["methods"]?.arrayValue)
        let names = catalog.compactMap { $0["name"]?.stringValue }
        #expect(Set(names) == Set(CLIControlRouter.catalog.map(\.name)))
        for expected in ["hello", "methods", "status", "spaces.list", "spaces.activate", "windows.list", "tabs.list", "tabs.open",
                         "tabs.activate", "tabs.close", "tabs.navigate", "tabs.reload", "tabs.back", "tabs.forward", "tabs.wait",
                         "tabs.read", "tabs.snapshot", "tabs.click", "tabs.fill", "tabs.type", "tabs.press", "tabs.eval", "tabs.screenshot"] {
            #expect(names.contains(expected), "Missing \(expected)")
        }
        let mutating = Set(catalog.filter { $0["mutates"] == true }.compactMap { $0["name"]?.stringValue })
        #expect(mutating.contains("tabs.open") && mutating.contains("tabs.click") && mutating.contains("tabs.eval"))
        #expect(!mutating.contains("tabs.list") && !mutating.contains("tabs.read") && !mutating.contains("tabs.snapshot"))
        let one = try await Self.call(client, "methods", ["name": "tabs.snapshot"])
        #expect(one.result?["methods"]?.arrayValue?.count == 1)
        #expect(one.result?["methods"]?[0]?["params"]?["type"] == "object")
        #expect(try await Self.call(client, "nope").error?.knownCode == .methodNotFound)

        let status = try await Self.call(client, "status")
        #expect(status.result?["windowCount"] == 1)
        #expect(status.result?["socket"]?.stringValue == controller.locator.socketURL.path)
        #expect(status.result?["activeSpaceID"]?.stringValue != nil)

        let spaces = try #require(try await Self.call(client, "spaces.list").result?["spaces"]?.arrayValue)
        #expect(spaces.count == 1)
        #expect(spaces.first?["active"] == true)
        let windows = try #require(try await Self.call(client, "windows.list").result?["windows"]?.arrayValue)
        #expect(windows.count == 1)

        // A private window is never listed.
        app.createPrivateCommandWindow()
        await app.waitForPrivateWindowCommands()
        await app.windows.waitForPendingCommands()
        #expect(app.windows.windows.values.contains { $0.isPrivateWindow })
        let afterPrivate = try #require(try await Self.call(client, "windows.list").result?["windows"]?.arrayValue)
        #expect(afterPrivate.count == 1)
        #expect(afterPrivate.first?["id"] == windows.first?["id"])

        let before = try #require(try await Self.call(client, "tabs.list").result?["tabs"]?.arrayValue)
        // The private window is in front: nothing else stands in for it.
        for (method, params) in [("tabs.open", ["url": "https://example.invalid/cli", "wait": false]), ("tabs.read", [:]),
                                 ("tabs.navigate", ["url": "https://example.invalid/cli"]), ("tabs.close", [:]), ("tabs.activate", [:]),
                                 ("spaces.activate", ["space": spaces[0]["id"] ?? .null])] as [(String, [String: CLIControlJSONValue])] {
            let refused = try await Self.call(client, method, params)
            #expect(refused.error?.knownCode == .privateWindowForbidden, "\(method)")
        }
        #expect(afterPrivate.first?["active"] == false)
        #expect(try await Self.call(client, "status").result?["activeTabID"] == .null)
        let opened = try await Self.call(client, "tabs.open", ["url": "https://example.invalid/cli", "wait": false, "window": windows[0]["id"] ?? .null])
        let tabID = try #require(opened.result?["id"]?.stringValue)
        #expect(opened.result?["active"] == false)
        let after = try #require(try await Self.call(client, "tabs.list", ["space": spaces[0]["name"] ?? .null]).result?["tabs"]?.arrayValue)
        #expect(after.count == before.count + 1)
        let row = try #require(after.first { $0["id"]?.stringValue == tabID })
        #expect(row["active"] == false)
        #expect(row["live"] == true)
        #expect(row["url"]?.stringValue?.hasPrefix("https://example.invalid") == true)
        let closed = try await Self.call(client, "tabs.close", ["tab": .string(tabID)])
        #expect(closed.result?["closed"] == true)
        #expect(try await Self.call(client, "tabs.read", ["tab": "ffffffff-0000-0000-0000-000000000000"]).error?.knownCode == .notFound)

        for blocked in ["javascript:alert(1)", "chrome://settings", "file:///etc/passwd", "data:text/html,hi", "devtools://devtools"] {
            let response = try await Self.call(client, "tabs.open", ["url": .string(blocked)])
            #expect(response.error?.knownCode == .navigationBlocked, "\(blocked) was not blocked")
            let navigate = try await Self.call(client, "tabs.navigate", ["url": .string(blocked)])
            #expect(navigate.error?.knownCode == .navigationBlocked, "\(blocked) was not blocked")
        }
        #expect(try await Self.call(client, "tabs.open", [:]).error?.knownCode == .invalidParams)
    }

    @Test("Session claims guard tabs; sessions.close closes only the session's own tabs")
    func sessionClaims() async throws {
        let app = try await Self.makeApp()
        defer { app.windows.shutdown() }
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = CLIControlController(app: app, locator: CLIControlSocketLocator(dataRoot: root), appVersion: "9.9", bundleID: "test.circa")
        controller.settingChanged(true)
        defer { controller.detach() }
        let client = try TestClient(path: controller.locator.socketURL.path)

        let methods = try #require(try await Self.call(client, "methods").result?["methods"]?.arrayValue)
        let mutates = Dictionary(uniqueKeysWithValues: methods.compactMap { method in
            method["name"]?.stringValue.map { ($0, method["mutates"] == true) }
        })
        #expect(mutates["sessions.list"] == false)
        #expect(mutates["sessions.close"] == true && mutates["tabs.claim"] == true && mutates["tabs.release"] == true)

        let user = try #require(try await Self.call(client, "tabs.open", ["url": "https://example.invalid/user", "wait": false]).result?["id"]?.stringValue)
        let opened = try await Self.call(client, "tabs.open", ["url": "https://example.invalid/a", "wait": false, "session": "agent-a"])
        #expect(opened.result?["session"] == "agent-a")
        let agentTab = try #require(opened.result?["id"]?.stringValue)
        let second = try #require(try await Self.call(client, "tabs.open",
            ["url": "https://example.invalid/a2", "wait": false, "session": "agent-a"]).result?["id"]?.stringValue)
        #expect(try await Self.call(client, "tabs.open", ["url": "https://example.invalid/x", "session": "bad name"]).error?.knownCode == .invalidParams)

        let sessions = try #require(try await Self.call(client, "sessions.list").result?["sessions"]?.arrayValue)
        #expect(sessions.count == 1)
        #expect(sessions.first?["name"] == "agent-a" && sessions.first?["tabCount"] == 2)
        #expect(Set(sessions.first?["tabIDs"]?.arrayValue?.compactMap(\.stringValue) ?? []) == [agentTab, second])

        let all = try #require(try await Self.call(client, "tabs.list").result?["tabs"]?.arrayValue)
        #expect(all.first { $0["id"]?.stringValue == agentTab }?["session"] == "agent-a")
        #expect(all.first { $0["id"]?.stringValue == user }?["session"] == nil)
        let mine = try #require(try await Self.call(client, "tabs.list", ["session": "agent-a"]).result?["tabs"]?.arrayValue)
        #expect(Set(mine.compactMap { $0["id"]?.stringValue }) == [agentTab, second])

        let found = try await Self.call(client, "tabs.list", ["session": "agent-a", "search": "INVALID/A2"])
        #expect(found.result?["tabs"]?.arrayValue?.compactMap { $0["id"]?.stringValue } == [second])
        let outside = try await Self.call(client, "tabs.list", ["session": "agent-a", "search": "/user"])
        #expect(outside.result?["tabs"] == [])
        #expect(try await Self.call(client, "tabs.wait", ["state": "hidden"]).error?.knownCode == .invalidParams)
        #expect(try await Self.call(client, "tabs.wait", ["selector": "div", "state": "bad"]).error?.knownCode == .invalidParams)

        // Another session can neither change nor close agent-a's tab, nor claim it without force.
        for (method, extra) in [("tabs.navigate", ["url": CLIControlJSONValue.string("https://example.invalid/b"), "wait": false]),
                                ("tabs.reload", [:]), ("tabs.eval", ["expression": "1"]), ("tabs.press", ["key": "Enter"]),
                                ("tabs.close", [:])] as [(String, [String: CLIControlJSONValue])] {
            var params = extra
            params["tab"] = .string(agentTab)
            params["session"] = "agent-b"
            let response = try await Self.call(client, method, params)
            #expect(response.error?.code == CLIControlSessionRegistry.tabClaimedCode, "\(method) was not refused")
            #expect(response.error?.message.contains("agent-a") == true)
        }
        // A session never closes an unclaimed user tab by mistake.
        #expect(try await Self.call(client, "tabs.close", ["tab": .string(user), "session": "agent-b"]).error?.code
                == CLIControlSessionRegistry.tabClaimedCode)
        #expect(try await Self.call(client, "tabs.claim", ["tab": .string(agentTab), "session": "agent-b"]).error?.code
                == CLIControlSessionRegistry.tabClaimedCode)
        #expect(try await Self.call(client, "tabs.release", ["tab": .string(agentTab), "session": "agent-b"]).error?.code
                == CLIControlSessionRegistry.tabClaimedCode)

        // agent-b claims and releases the user tab.
        #expect(try await Self.call(client, "tabs.claim", ["tab": .string(user), "session": "agent-b"]).result?["session"] == "agent-b")
        #expect(try await Self.call(client, "tabs.release", ["tab": .string(user), "session": "agent-b"]).result?["released"] == true)

        let closed = try await Self.call(client, "sessions.close", ["session": "agent-a"])
        #expect(closed.result?["closedCount"] == 2)
        #expect(Set(closed.result?["closedTabIDs"]?.arrayValue?.compactMap(\.stringValue) ?? []) == [agentTab, second])
        let remaining = try #require(try await Self.call(client, "tabs.list").result?["tabs"]?.arrayValue)
        let remainingIDs = Set(remaining.compactMap { $0["id"]?.stringValue })
        #expect(remainingIDs.contains(user))
        #expect(!remainingIDs.contains(agentTab) && !remainingIDs.contains(second))
        #expect(try await Self.call(client, "sessions.list").result?["sessions"]?.arrayValue?.isEmpty == true)
        #expect(try await Self.call(client, "sessions.close", [:]).error?.knownCode == .invalidParams)
    }

    @Test("Session registry validates names, refuses foreign claims and prunes closed tabs")
    func sessionRegistry() throws {
        let registry = CLIControlSessionRegistry()
        let (a, b) = (UUID(), UUID())
        for bad in ["", "has space", String(repeating: "x", count: 65), "café", "a/b"] {
            #expect(throws: CLIControlErrorBody.self) { try registry.claim(tabID: a, session: bad, force: false) }
        }
        try registry.claim(tabID: a, session: "one", force: false)
        try registry.claim(tabID: b, session: "one.2_x-y", force: false)
        #expect(throws: CLIControlErrorBody.self) { try registry.claim(tabID: a, session: "two", force: false) }
        #expect(try !registry.release(tabID: a, session: "two"))
        try registry.claim(tabID: a, session: "two", force: true)
        #expect(registry.owner(of: a) == "two")
        #expect(registry.claimedTabs(for: "one").isEmpty)
        #expect(registry.listSessions().map(\.name) == ["one.2_x-y", "two"])
        try registry.prune(existingTabIDs: [b])
        #expect(registry.owner(of: a) == nil)
        #expect(registry.listSessions().map(\.name) == ["one.2_x-y"])
        #expect(try registry.release(tabID: b, session: nil))
        #expect(registry.listSessions().isEmpty)
    }

    @Test("Persistent sessions restore only their own live tab UUIDs and forget released claims")
    func persistentClaims() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BrowserStore()
        let main = await store.createProfile(name: "Main")
        let home = try await store.createSpace(name: "Home", profileID: main)
        let pair = try await store.createCLIIsolation(name: "saved", root: root)
        let window = try await store.createWindow(activeSpaceID: pair.spaceID)
        let context = try await store.captureContext(in: window)
        let url = URL(string: "https://example.test/never-persist-this")!
        let first = try await store.openTabAndCaptureDelivery(url: url, from: context, activate: false)
        let second = try await store.openTabAndCaptureDelivery(url: url, from: context, activate: false)
        let third = try await store.openTabAndCaptureDelivery(url: url, from: context, activate: false)
        let homeWindow = try await store.createWindow(activeSpaceID: home)
        let unrelated = try await store.openTabAndCaptureDelivery(url: url, from: store.captureContext(in: homeWindow), activate: false)
        let registry = CLIControlSessionRegistry()
        try registry.synchronize(with: await store.sessionDocument(), in: root)
        try registry.bind(pair)
        #expect(throws: CLIControlErrorBody.self) { try registry.bind(pair) }
        for tab in [first, second, third] { try registry.claim(tabID: tab.id.rawValue, session: pair.name, force: false) }
        try registry.claim(tabID: third.id.rawValue, session: "volatile", force: true)
        try registry.claim(tabID: unrelated.id.rawValue, session: "volatile", force: false)
        let file = root.appendingPathComponent("CLIIsolations/sessions.json")
        let mode = try #require(Self.mode(file.path))
        #expect(mode & 0o777 == 0o600)
        let contents = try String(contentsOf: file, encoding: .utf8)
        #expect(!contents.contains("never-persist-this") && !contents.contains("volatile"))
        try await store.closeOccurrence(second.occurrenceID, from: context)
        let restored = CLIControlSessionRegistry()
        try restored.synchronize(with: await store.sessionDocument(), in: root)
        #expect(restored.persistent[pair.name] == pair && restored.unavailable.isEmpty)
        #expect(restored.claimedTabs(for: pair.name) == [first.id.rawValue])
        #expect(restored.owner(of: unrelated.id.rawValue) == nil)
        #expect(restored.owner(of: third.id.rawValue) == nil)
        #expect(try restored.release(tabID: first.id.rawValue, session: pair.name))
        let afterRelease = CLIControlSessionRegistry()
        try afterRelease.synchronize(with: await store.sessionDocument(), in: root)
        #expect(afterRelease.persistent[pair.name] == pair && afterRelease.claimedTabs(for: pair.name).isEmpty)
        try afterRelease.removeSession(pair.name)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try BrowserCLIIsolation.load(pair.spaceID, root: root) == pair)
    }

    @Test("Missing ownership records or foreign tabs cannot restore a persistent claim")
    func stalePersistentClaims() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BrowserStore()
        let main = await store.createProfile(name: "Main")
        let home = try await store.createSpace(name: "Home", profileID: main)
        let window = try await store.createWindow(activeSpaceID: home)
        let user = try await store.openTabAndCaptureDelivery(url: URL(string: "https://example.test")!,
            from: store.captureContext(in: window), activate: true)
        let pair = try await store.createCLIIsolation(name: "saved", root: root)
        try BrowserCLISession.save([.init(isolation: pair, tabIDs: [user.id.rawValue])], in: root)
        let registry = CLIControlSessionRegistry()
        try registry.synchronize(with: await store.sessionDocument(), in: root)
        #expect(registry.claimedTabs(for: pair.name).isEmpty)
        #expect(try BrowserCLISession.load(in: root).first?.tabIDs.isEmpty == true)
        try pair.forget(in: root)
        let after = CLIControlSessionRegistry()
        try after.synchronize(with: await store.sessionDocument(), in: root)
        #expect(after.unavailable.contains(pair.name))
        #expect(throws: CLIControlErrorBody.self) { try after.requireAvailable(pair.name) }
        #expect(throws: CLIControlErrorBody.self) { try after.claim(tabID: user.id.rawValue, session: pair.name, force: true) }
        try after.removeSession(pair.name)
        #expect(after.persistent.isEmpty)
    }

    @Test("Same-origin frames get @f refs with top-level coordinates; cross-origin frames are only noted")
    func frameRefs() async throws {
        let inner = #"<body style='margin:0'><input id=q style='position:absolute;left:10px;top:20px;width:100px;height:20px;margin:0;padding:0;border:0' aria-label='Query'><button style='position:absolute;left:10px;top:60px'>Inside Frame</button><iframe style='position:absolute;left:150px;top:0;width:140px;height:100px;border:0' srcdoc=&quot;<button>Nested</button>&quot;></iframe></body>"#
        let page = try await ScriptPage.load("""
        <html><body style="margin:0">
        <button id=top>Top</button>
        <iframe id=f title="Search" style="position:absolute;left:100px;top:200px;width:300px;height:150px;border:0;padding:0" srcdoc="\(inner)"></iframe>
        <iframe sandbox srcdoc="<button>Hidden</button>" src="https://other.example/embed?token=secret" style="position:absolute;left:500px;top:0;width:100px;height:100px"></iframe>
        </body></html>
        """)
        let snapshot = try await page.run(CLIControlPageScripts.snapshotScript(interactive: true, selector: nil, maxElements: 100, firstElementID: 1))
        let elements = try #require(snapshot["elements"] as? [[String: Any]])
        let refs = elements.compactMap { $0["ref"] as? String }
        #expect(refs == ["@e1", "@f1e1", "@f1e2", "@f2e1"])
        #expect(elements.first { $0["ref"] as? String == "@f1e2" }?["frame"] as? String == "f1")
        let text = try #require(snapshot["text"] as? String)
        #expect(text.contains(#"[@e1] button "Top""#))
        #expect(text.contains(#"iframe f1 "Search""#))
        #expect(text.contains(#"  [@f1e2] button "Inside Frame""#))
        #expect(text.contains(#"    [@f2e1] button "Nested""#))
        #expect(text.contains("[iframe cross-origin"))
        #expect(!text.contains("secret") && !text.contains("Hidden"))
        #expect(elements.contains { $0["crossOrigin"] as? Bool == true })

        // Coordinates are in the top document's viewport: frame offset plus element offset.
        let resolved = try await page.run(CLIControlPageScripts.resolveElementScript(ref: "@f1e1", selector: nil))
        #expect(resolved["frame"] as? String == "f1")
        #expect(abs((resolved["x"] as? Double ?? 0) - 160) < 0.5)
        #expect(abs((resolved["y"] as? Double ?? 0) - 230) < 0.5)
        #expect(try await page.value("document.elementFromPoint(160, 230).id") as? String == "f")
        #expect(try await page.value(#"document.getElementById("f").contentDocument.elementFromPoint(60, 30).id"#) as? String == "q")

        #expect(try await page.run(CLIControlPageScripts.prepareFillScript(ref: "@f1e1", selector: nil, value: "hello", useNativeSetter: true))["filled"] as? Bool == true)
        #expect(try await page.value(#"document.getElementById("f").contentDocument.getElementById("q").value"#) as? String == "hello")
        #expect(try await page.run(CLIControlPageScripts.readValueScript(ref: "@f1e1", selector: nil))["value"] as? String == "hello")
        // Refs are stable across snapshots.
        let again = try await page.run(CLIControlPageScripts.snapshotScript(interactive: true, selector: nil, maxElements: 100, firstElementID: 101))
        #expect((again["elements"] as? [[String: Any]])?.compactMap { $0["ref"] as? String } == refs)
        #expect(try await page.run(CLIControlPageScripts.resolveElementScript(ref: "@f9e1", selector: nil))["error"] as? String == "stale_ref")
        #expect(try await page.run(CLIControlPageScripts.resolveElementScript(ref: "@x1", selector: nil))["error"] as? String == "invalid_params")

        // Removing the frame turns its refs stale.
        _ = try await page.value(#"document.getElementById("f").remove(); true"#)
        #expect(try await page.run(CLIControlPageScripts.resolveElementScript(ref: "@f1e1", selector: nil))["error"] as? String == "stale_ref")
        #expect(try await page.run(CLIControlPageScripts.resolveElementScript(ref: "@f2e1", selector: nil))["error"] as? String == "stale_ref")
        #expect(try await page.run(CLIControlPageScripts.prepareFillScript(ref: "@f1e1", selector: nil, value: "x", useNativeSetter: true))["error"] as? String == "stale_ref")
        #expect(try await page.run(CLIControlPageScripts.resolveElementScript(ref: "@e1", selector: nil))["name"] as? String == "Top")
    }

    @Test("Turning the setting on serves the socket at once; turning it off removes it and drops clients")
    func settingToggle() async throws {
        let environment = PreviewEnvironment()
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = CLIControlController(app: nil, locator: CLIControlSocketLocator(dataRoot: root), appVersion: "1", bundleID: "test")
        defer { controller.detach() }
        controller.observe(environment.settings)
        #expect(environment.settings.document.allowCommandLineControl == false)
        #expect(!controller.isRunning)
        #expect(Self.mode(controller.locator.socketURL.path) == nil)

        try await environment.settings.setAllowCommandLineControl(true)
        #expect(controller.isRunning)
        #expect(Self.mode(controller.locator.socketURL.path).map { $0 & S_IFMT } == S_IFSOCK)
        let client = try TestClient(path: controller.locator.socketURL.path)
        let line = try CLIControlWire.encodeLine(CLIControlRequest(id: .int(1), method: "hello"))
        let reply = try #require(try await client.exchange([line.dropLast()]).first)
        // Without an application the router reports that Circa is not ready, but it answers.
        #expect(reply.id == .int(1))

        try await environment.settings.setAllowCommandLineControl(false)
        #expect(!controller.isRunning)
        #expect(Self.mode(controller.locator.socketURL.path) == nil)
        #expect(Self.mode(controller.locator.metadataURL.path) == nil)
        #expect(try await client.readsEOF())
    }

    @Test("Synthetic force-enable serves even with the setting off")
    func forcedSynthetic() throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = CLIControlController(app: nil, locator: CLIControlSocketLocator(dataRoot: root), appVersion: "1",
                                              bundleID: "test", forceEnabled: true)
        controller.settingChanged(false)
        #expect(controller.isRunning)
        controller.detach()
        #expect(!controller.isRunning)
    }

    @Test("Prompted peers: session approval is remembered, Allow Once and Deny are not")
    func doorbellPolicy() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = CLIControlController(app: nil, locator: CLIControlSocketLocator(dataRoot: root), appVersion: "1", bundleID: "test")
        controller.serverSigning = ("TEAMID1234", "aa")
        controller.settingChanged(true)
        defer { controller.detach() }
        var answers: [CLIControlDoorbellDecision] = [.allowForSession]
        var asked: [Bool] = []
        controller.askUser = { _, allowOnceOnly in asked.append(allowOnceOnly); return answers.isEmpty ? .deny : answers.removeFirst() }
        let tool = CLIControlPeerIdentity(uid: geteuid(), pid: 1, executablePath: "/usr/local/bin/agent",
                                          signingIdentifier: "dev.agent", teamIdentifier: "OTHERTEAM", cdHashHex: "bb")
        #expect(await controller.authorize(tool))
        #expect(await controller.authorize(tool))
        #expect(asked == [false])
        let shell = CLIControlPeerIdentity(uid: geteuid(), pid: 2, executablePath: "/bin/zsh", signingIdentifier: "com.apple.zsh",
                                           teamIdentifier: nil, cdHashHex: "cc")
        answers = [.allowForSession]
        #expect(await controller.authorize(shell))
        answers = [.deny]
        #expect(!(await controller.authorize(shell)))
        #expect(asked == [false, true, true])
        let stranger = CLIControlPeerIdentity(uid: geteuid() &+ 1, pid: 3)
        #expect(!(await controller.authorize(stranger)))
        controller.settingChanged(false)
        #expect(controller.sessionApprovedKeys.isEmpty)
        #expect(!(await controller.authorize(tool)))
    }

    // MARK: Pure helpers

    @Test("Navigation validation admits only web pages")
    func navigationValidation() throws {
        #expect(try CLIControlRouter.validateNavigationURL("https://example.com/a").host == "example.com")
        #expect(try CLIControlRouter.validateNavigationURL(" http://example.com ").scheme == "http")
        for blocked in ["javascript:alert(1)", "chrome://settings", "file:///etc/passwd", "data:text/html,x", "devtools://devtools/x",
                        "about:blank", "view-source:https://example.com"] {
            #expect(throws: CLIControlErrorBody.self) { try CLIControlRouter.validateNavigationURL(blocked) }
            #expect((try? CLIControlRouter.validateNavigationURL(blocked)) == nil)
            do { _ = try CLIControlRouter.validateNavigationURL(blocked) }
            catch let error as CLIControlErrorBody { #expect(error.knownCode == .navigationBlocked, "\(blocked)") }
        }
        #expect(throws: CLIControlErrorBody.self) { try CLIControlRouter.validateNavigationURL("https://") }
    }

    @Test("Key combinations parse into key and modifiers")
    func keyParsing() throws {
        #expect(try CLIControlRouter.keyEvent(key: "Meta+a", modifiers: []) == BrowserCLIKeyEvent(key: "a", modifiers: ["Meta"]))
        #expect(try CLIControlRouter.keyEvent(key: "Enter", modifiers: ["shift"]) == BrowserCLIKeyEvent(key: "Enter", modifiers: ["shift"]))
        #expect(try CLIControlRouter.keyEvent(key: "+", modifiers: []) == BrowserCLIKeyEvent(key: "+", modifiers: []))
        #expect(try CLIControlRouter.keyEvent(key: "Shift++", modifiers: []) == BrowserCLIKeyEvent(key: "+", modifiers: ["Shift"]))
        #expect(throws: CLIControlErrorBody.self) { try CLIControlRouter.keyEvent(key: "Hyper+x", modifiers: []) }
    }

    @Test("Script arguments are embedded as inert literals")
    func scriptLiterals() {
        #expect(CLIControlPageScripts.literal(nil) == "null")
        #expect(CLIControlPageScripts.literal(#"a"b</script>"#) == #""a\"b<\/script>""# || CLIControlPageScripts.literal(#"a"b</script>"#) == #""a\"b</script>""#)
        let separator = CLIControlPageScripts.literal("x\u{2028}y")
        #expect(!separator.contains("\u{2028}"))
        #expect(separator.contains("\\u2028"))
    }

    @Test("Open shadow roots participate in role lookup, strict CSS checks, waits and masked reads")
    func shadowTargets() async throws {
        let page = try await ScriptPage.load("""
          <button>First</button><section></section>
          <script>document.querySelector("section").attachShadow({mode:"open"}).innerHTML =
          '<button id="save" aria-labelledby="caption">Go</button><span id="caption">Save</span><input type="password" value="hidden">';</script>
          """)
        let find = CLIControlPageScripts.snapshotScript(interactive: false, selector: nil, maxElements: 2,
            firstElementID: 45, role: "button", name: "save")
        let rows = try #require(try await page.run(find)["elements"] as? [[String: Any]])
        #expect(rows.count == 1)
        #expect(rows.first?["ref"] as? String == "@e45")
        let inspect = CLIControlPageScripts.inspectScript(ref: "@e45", selector: nil, generation: nil, property: "text")
        #expect(try await page.run(inspect)["value"] as? String == "Go")
        let password = CLIControlPageScripts.inspectScript(ref: nil, selector: "input", generation: nil, property: "value")
        #expect(try await page.run(password)["value"] as? String == "••••")
        let strict = CLIControlPageScripts.resolveElementScript(ref: nil, selector: "button", strict: true)
        #expect(try await page.run(strict)["error"] as? String == "invalid_params")
        let wait = CLIControlPageScripts.waitCheckScript(selector: "#save", text: nil, state: .visible)
        #expect(try await page.run(wait)["selector"] as? Bool == true)
    }

    @Test("Diff outlines isolate sessions, encode one splice and reset on navigation")
    func outlineDeltas() {
        var cache = CLIControlDiffCache()
        var key = CLIControlDiffCache.Key(tab: UUID(), session: "a", selector: nil, interactive: true, maximum: 10)
        func compare(_ text: String, _ generation: String = "1") -> CLIControlJSONValue {
            cache.compare(["generation": .string(generation), "url": "https://example.test", "text": .string(text)], key: key)
        }
        #expect(compare("a\nb\nc")["kind"] == "full")
        #expect(compare("a\nb\nc")["kind"] == "unchanged")
        let delta = compare("a\nd\ne\nc")
        #expect(delta["start"] == 1 && delta["removed"] == 1 && delta["inserted"] == 2)
        #expect(delta["text"] == "d\ne")
        #expect(compare("a", "2")["kind"] == "full")
        key = .init(tab: key.tab, session: "b", selector: nil, interactive: true, maximum: 10)
        #expect(compare("a", "2")["kind"] == "full")
    }

    @Test("Limits apply to all clients, survive restart as denied and reset only on a settings transition")
    func limitedAccess() async throws {
        let root = Self.temporaryRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let router = CLIControlRouter(app: nil, appVersion: "1", bundleID: "test.circa")
        router.configureLimit(in: root)
        let limit = await router.handle(.init(id: .int(1), method: "access.limit", params: ["ttl": 30, "origin": "https://EXAMPLE.test"]))
        #expect(limit.result?["readOnly"] == true)
        #expect(limit.result?["origin"] == "https://example.test:443")
        #expect(router.limit?.allowsURL(URL(string: "https://example.test/path")!) == true)
        #expect(router.limit?.allowsURL(URL(string: "http://example.test/path")!) == false)
        #expect(router.limit?.allowsURL(URL(string: "https://example.test:444/")!) == false)
        #expect(throws: CLIControlErrorBody.self) { try CLIControlLimit.parseOrigin("https://example.test/path") }
        let denied = await router.handle(.init(id: .int(2), method: "tabs.eval", params: ["expression": "1", "session": "other"]))
        #expect(denied.error?.knownCode == .unauthorized)
        let answer = await router.handle(.init(id: .int(5), method: "tabs.dialog", params: ["tab": "1", "action": "accept"]))
        #expect(answer.error?.knownCode == .unauthorized)
        for (method, params) in [("spaces.destroyIsolation", ["spaceID": "1", "profileID": "2"]),
            ("sessions.create", ["session": "temp", "temporary": true]),
            ("sessions.create", ["session": "saved", "persistent": true]),
            ("tabs.upload", ["tab": "id", "selector": "input", "origin": "https://example.test", "filename": "test", "dataBase64": ""])] as [(String, [String: CLIControlJSONValue])] {
            let refused = await router.handle(.init(id: .int(6), method: method, params: params))
            #expect(refused.error?.knownCode == .unauthorized)
        }
        let extend = await router.handle(.init(id: .int(3), method: "access.limit", params: ["ttl": 1000]))
        #expect(extend.error?.knownCode == .unauthorized)
        let controller = CLIControlController(app: nil, locator: .init(dataRoot: root), appVersion: "1", bundleID: "test.circa")
        defer { controller.detach() }
        controller.settingChanged(true)
        #expect(controller.router.limit?.expired == true)
        let expired = await controller.router.handle(.init(id: .int(4), method: "tabs.read"))
        #expect(expired.error?.knownCode == .unauthorized)
        controller.settingChanged(false)
        #expect(controller.router.limit == nil)
    }

    @Test("Watch subscribers filter network and console independently and account for overflow")
    func nativeEvents() async throws {
        let observers = BrowserCLIObservers()
        let first = UUID(), second = UUID()
        var console: [BrowserCLIEvent] = []
        let queue = CLIControlEventQueue(capacity: 2)
        observers.add(first, network: true, console: false) { queue.push(.engine($0)) }
        observers.add(second, network: false, console: true) { console.append($0) }
        observers.send(.console("warning"))
        observers.send(.network(.started, 10, "Fetch", 0))
        observers.send(.network(.response, 10, "Fetch", 204))
        observers.send(.network(.finished, 10, "Other", 0))
        #expect(console == [.console("warning")])
        #expect(queue.takeDropped() == 1)
        #expect(queue.takeDropped() == 0)
        observers.remove(first)
        #expect(observers.console && !observers.network)
        observers.send(.navigation("loaded"))
        observers.remove(second)
        #expect(observers.isEmpty)
        #expect(console.last == .navigation("loaded"))
        queue.finish()
        var events: [BrowserCLIEvent] = []
        for await update in queue.stream {
            if case .engine(let event) = update { events.append(event) }
        }
        #expect(events == [.network(.response, 10, "Fetch", 204), .network(.finished, 10, "Fetch", 0)])
    }

    @Test("Network idle waits for all observed requests and a continuous quiet window")
    func idleWindow() {
        let start = ContinuousClock.now
        let idle = CLIControlNetworkIdle(now: start)
        #expect(!idle.quiet(at: start.advanced(by: .milliseconds(499))))
        for id: UInt64 in [1, 2, 2] { idle.receive(.network(.started, id, "Fetch", 0), now: start) }
        idle.receive(.network(.failed, 1, "Fetch", 0), now: start)
        #expect(!idle.quiet(at: start.advanced(by: .seconds(2))))
        let end = start.advanced(by: .seconds(3))
        idle.receive(.network(.finished, 2, "Other", 0), now: end)
        idle.receive(.console("info"), now: end.advanced(by: .milliseconds(250)))
        #expect(!idle.quiet(at: end.advanced(by: .milliseconds(499))))
        #expect(idle.quiet(at: end.advanced(by: .milliseconds(500))))
        idle.receive(.gap, now: end)
        #expect(idle.incomplete && !idle.quiet(at: end.advanced(by: .seconds(2))))
    }

    @Test("Accessible node registration preserves identity and excludes closed trees")
    func registerAccessibleNode() async throws {
        let page = try await ScriptPage.load("""
          <button>Save</button><div></div><script>
          window.hiddenButton = document.querySelector("div").attachShadow({mode:"closed"}).appendChild(document.createElement("button"));
          hiddenButton.textContent = "Hidden";</script>
          """)
        let register = CLIControlPageScripts.registerAccessibleNode
        let first = try await page.run("(\(register)).call(document.querySelector('button'), 431)")
        #expect(first["ref"] as? String == "@e431")
        let next = try await page.run("(\(register)).call(document.querySelector('button'), 432)")
        #expect(next["ref"] as? String == "@e431")
        let blocked = try await page.run("({ blocked: (\(register)).call(hiddenButton, 433) === null })")
        #expect(blocked["blocked"] as? Bool == true)
        _ = try await page.value("document.querySelector('button').outerHTML = '<button>Save</button>'")
        let replacement = try await page.run("(\(register)).call(document.querySelector('button'), 434)")
        #expect(replacement["ref"] as? String == "@e434")
        let stale = CLIControlPageScripts.resolveElementScript(ref: "@e431", selector: nil)
        #expect(try await page.run(stale)["error"] as? String == "stale_ref")
    }

    @Test("Constrained fields reject invalid values without changing the original or firing edits")
    func constrainedFields() async throws {
        let page = try await ScriptPage.load("""
        <input id=d type=date value=2026-12-24><input id=n type=number value=23>
        <label>Country<select><option>France</option><option>Gabon</option></select></label>
        <script>window.edits=0;document.addEventListener('input',()=>window.edits++)</script>
        """)
        for (selector, original) in [("#d", "2026-12-24"), ("#n", "23")] {
            let fill = CLIControlPageScripts.prepareFillScript(ref: nil, selector: selector, value: "invalid", useNativeSetter: false)
            #expect(try await page.run(fill)["error"] as? String == "invalid_params")
            #expect(try await page.value("document.querySelector('\(selector)').value") as? String == original)
        }
        #expect(try await page.value("window.edits") as? Int == 0)
        let script = CLIControlPageScripts.snapshotScript(interactive: true, selector: nil, maxElements: 10, firstElementID: 1)
        let elements = try #require(try await page.run(script)["elements"] as? [[String: Any]])
        #expect(elements.last?["name"] as? String == "Country")
    }

    @Test("A CLI isolation is a fresh, durable pair that cannot authorize a different or shared profile")
    func isolationProof() async throws {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BrowserStore()
        let profile = await store.createProfile(name: "Main")
        let main = try await store.createSpace(name: "Main", profileID: profile)
        let window = try await store.createWindow(activeSpaceID: main)
        let pair = try await store.createCLIIsolation(name: "Test", root: root)
        #expect(try BrowserCLIIsolation.load(pair.spaceID, root: root.standardizedFileURL) == pair)
        try pair.markRemoval(in: root)
        #expect(try BrowserCLIIsolation.load(pair.spaceID, root: root)?.removalStarted == true)
        #expect(try BrowserCLIIsolation.load(main, root: root) == nil)
        #expect(try await store.captureWindowState(in: window).snapshot.activeSpaceID == main)
        await #expect(throws: BrowserStoreError.self) { try await store.createCLIIsolation(name: "TEST", root: root) }
        await #expect(throws: BrowserStoreError.self) {
            try await store.removeSettingsSpace(main, expectedProfileID: profile, isolation: pair)
        }
        _ = try await store.createSpace(name: "Other", profileID: pair.profileID)
        await #expect(throws: BrowserSettingsError.self) {
            try await store.removeSettingsSpace(pair.spaceID, expectedProfileID: pair.profileID, isolation: pair)
        }
        let fresh = try await store.createCLIIsolation(name: "Fresh", root: root)
        try await store.removeSettingsSpace(fresh.spaceID, expectedProfileID: fresh.profileID, isolation: fresh)
        try await store.removeSettingsProfile(fresh.profileID)
        try fresh.forget(in: root)
        #expect(try BrowserCLIIsolation.load(fresh.spaceID, root: root) == nil)
    }

    @Test("Detailed observers keep request paths private and discard redirects outside the allowed origin")
    func scopedNetworkDetails() throws {
        let raw = #"{"origin":"https://example.test/","method":"POST","path":"/sample"}"#
        let details = try JSONDecoder().decode(BrowserCLINetworkDetails.self, from: Data(raw.utf8))
        let hub = BrowserCLIObservers()
        var summary: [BrowserCLIEvent] = [], full: [BrowserCLIEvent] = []
        let token = UUID()
        hub.add(UUID(), network: true, console: false) { summary.append($0) }
        hub.add(token, network: true, console: false, detailed: true) { full.append($0) }
        let event = BrowserCLIEvent.network(.started, 10, "Fetch", 0, details: details)
        hub.send(event)
        #expect(summary == [.network(.started, 10, "Fetch", 0)] && full == [event])
        hub.remove(token)
        #expect(!hub.detailed && hub.network)
        var requests = CLIRequestDetails(origin: "https://example.test:443")
        let start = ContinuousClock.now
        #expect(requests.project(.started, key: 10, status: 0, details: details, now: start)["path"] == "/sample")
        _ = requests.project(.response, key: 10, status: 404, details: nil, now: start)
        let done = requests.project(.finished, key: 10, status: 0, details: nil, now: start.advanced(by: .milliseconds(90)))
        #expect(done["status"] == 404 && done["elapsedMs"] == 90 && done["method"] == "POST")
        #expect(requests.project(.failed, key: 10, status: 0, details: nil).isEmpty)
        _ = requests.project(.started, key: 11, status: 0, details: details)
        let other = try JSONDecoder().decode(BrowserCLINetworkDetails.self, from: Data(raw.replacingOccurrences(of: "example.test", with: "other.test").utf8))
        #expect(requests.project(.started, key: 11, status: 0, details: other).isEmpty)
        #expect(requests.project(.finished, key: 11, status: 0, details: details).isEmpty)
    }

    @Test("End events retain their resource type, then forget the correlation")
    func terminalResourceType() {
        let hub = BrowserCLIObservers()
        var received: [BrowserCLIEvent] = []
        hub.add(UUID(), network: true, console: false) { received.append($0) }
        hub.send(.network(.started, 11, "Fetch", 0))
        hub.send(.network(.finished, 11, "Other", 0))
        hub.send(.network(.failed, 11, "Other", 0))
        #expect(received[1] == .network(.finished, 11, "Fetch", 0))
        #expect(received[2] == .network(.failed, 11, "Other", 0))
    }

    @Test("Multiple files are assigned together or refused before changing the control")
    func attachmentBatch() async throws {
        let page = try await ScriptPage.load("""
          <input type=file multiple id=many onchange="window.n=(window.n||0)+1">
          <input type=file id=one>
          """)
        let origin = try #require(try await page.value("location.protocol+'//'+location.hostname+':'+(location.port || (location.protocol==='https:'?'443':'80'))") as? String)
        func script(_ selector: String) -> String {
            CLIControlPageScripts.attachFiles(ref: nil, selector: selector, generation: nil, origin: origin,
                files: [("first.txt", "QQ=="), ("second.txt", "QkM=")])
        }
        let refused = try await page.run(script("#one"))
        #expect(refused["error"] as? String == "invalid_params")
        #expect(try await page.value("document.querySelector('#one').files.length") as? Int == 0)
        let attached = try await page.run(script("#many"))
        #expect(attached["attached"] as? Bool == true)
        let files = try await page.value("Array.from(document.querySelector('#many').files, f => f.name + ':' + f.size)") as? [String]
        #expect(files == ["first.txt:1", "second.txt:2"])
        #expect(try await page.value("window.n") as? Int == 1)
    }

    @Test("Frame operations reject the main document and obey access limits")
    func explicitFrameGuards() async throws {
        let page = try await ScriptPage.load("<button onclick='window.called=true'>Click</button>")
        let script = CLIControlPageScripts.frameScript(origin: "https://example.test:443", action: "click",
            ref: nil, selector: "button", generation: nil, value: nil, interactive: false, firstID: 1)
        let result = try await page.run("JSON.parse(" + script + ")")
        #expect(result["error"] as? String == "invalid_params")
        #expect(try await page.value("window.called === true") as? Bool == false)
        let limit = CLIControlLimit(deadline: .now.advanced(by: .seconds(30)))
        #expect(throws: CLIControlErrorBody.self) { try limit.authorize(.tabsFrame) }
        #expect(throws: CLIControlErrorBody.self) { try limit.authorize(.tabsDrag) }
        #expect(throws: CLIControlErrorBody.self) { try limit.authorize(.tabsHover) }
    }

    @Test("Drag resolves both endpoints in one document and does not synthesize HTML events for pointer controls")
    func dragTargets() async throws {
        let page = try await ScriptPage.load("<button>One</button> <button>Two</button>")
        let outline = try await page.run(CLIControlPageScripts.snapshotScript(interactive: true, selector: nil, maxElements: 2, firstElementID: 1))
        let key = try #require(outline["generation"] as? String)
        let pointer = try await page.run(CLIControlPageScripts.dragScript(source: "@e1", destination: "@e2", generation: key))
        #expect(pointer["mode"] as? String == "pointer")
        let same = try await page.run(CLIControlPageScripts.dragScript(source: "@e1", destination: "@e1", generation: key))
        #expect(same["error"] as? String == "invalid_params")
        let stale = try await page.run(CLIControlPageScripts.dragScript(source: "@e1", destination: "@e2", generation: "old"))
        #expect(stale["error"] as? String == "stale_ref")
    }

    @Test("Interactive snapshots identify file controls and advertised formats without a local value")
    func fileControlsInSnapshots() async throws {
        let page = try await ScriptPage.load("<input type='FILE' accept='.pdf, image/png'><input type='file'>")
        let script = CLIControlPageScripts.snapshotScript(interactive: true, selector: nil, maxElements: 10, firstElementID: 1)
        let result = try await page.run(script)
        let rows = try #require(result["elements"] as? [[String: Any]])
        try #require(rows.count == 2)
        #expect(rows.allSatisfy { $0["role"] as? String == "button" && $0["type"] as? String == "file" && $0["value"] == nil })
        #expect(rows[0]["accept"] as? String == ".pdf, image/png" && rows[1]["accept"] == nil)
        let text = try #require(result["text"] as? String)
        #expect(text.contains(#"type=file accept=".pdf, image/png""#))
    }

    @Test("Readiness probes wait for writable, visible controls without focusing or changing them")
    func actionProbe() async throws {
        let page = try await ScriptPage.load("<input readonly value='keep'>")
        let probe = CLIControlPageScripts.resolveElementScript(ref: nil, selector: "input", focus: false, probeID: 21, writing: true)
        #expect(try await page.run(probe)["error"] as? String == "not_found")
        _ = try await page.value("document.querySelector('input').readOnly=false")
        #expect(try await page.run(probe)["ref"] as? String == "@e21")
        #expect(try await page.value("document.querySelector('input').value") as? String == "keep")
        #expect(try await page.value("document.activeElement.tagName") as? String != "INPUT")
    }

    @Test("Selector states distinguish missing, hidden and visible elements using the first match")
    func selectorStates() async throws {
        let page = try await ScriptPage.load("<button hidden>First</button><button>Second</button>")
        for (selector, expected) in [("button", [true, false, false, true]), ("button:last-child", [true, false, true, false]),
                                     ("input", [false, true, false, true])] {
            for (state, matches) in zip(CLIControlSelectorState.allCases, expected) {
                let script = CLIControlPageScripts.waitCheckScript(selector: selector, text: nil, state: state)
                #expect(try await page.run(script)["selector"] as? Bool == matches)
            }
        }
        let invalid = CLIControlPageScripts.waitCheckScript(selector: "[", text: nil, state: .hidden)
        #expect(try await page.run(invalid)["error"] as? String == "invalid_params")
    }

    @Test("Page scripts mask sensitive fields, never reuse refs and refuse stale ones")
    func pageScripts() async throws {
        let page = try await ScriptPage.load("""
        <html><body>
        <h1>Release</h1>
        <label for=n>Release notes</label><input id=n value="hello">
        <input type=password value="hunter2" aria-label="Password">
        <input name="cc-number" value="4111111111111111" placeholder="Card">
        <input autocomplete="one-time-code" value="123456">
        <select id=s><option value=a>Alpha</option><option value=b>Beta</option></select>
        <input type=checkbox id=c>
        <button id=save>Save</button>
        <div contenteditable="true" id=ce>edit me</div>
        </body></html>
        """)
        let first = try await page.run(CLIControlPageScripts.snapshotScript(interactive: true, selector: nil, maxElements: 100, firstElementID: 1))
        let elements = try #require(first["elements"] as? [[String: Any]])
        let refs = elements.compactMap { $0["ref"] as? String }
        #expect(refs == ["@e1", "@e2", "@e3", "@e4", "@e5", "@e6", "@e7", "@e8"])
        let text = try #require(first["text"] as? String)
        #expect(text.contains(#"[@e1] textbox "Release notes" value="hello""#))
        #expect(text.contains(#"button "Save""#))
        #expect(!text.contains("hunter2") && !text.contains("4111") && !text.contains("123456"))
        #expect(elements.filter { $0["value"] as? String == "••••" }.count == 3)
        let generation = try #require(first["generation"] as? String)

        // A second snapshot keeps refs; a new element gets a fresh number.
        _ = try await page.run(#"(() => { document.getElementById("save").remove(); const b = document.createElement("button"); b.textContent = "Publish"; document.body.appendChild(b); return true; })()"#)
        let second = try await page.run(CLIControlPageScripts.snapshotScript(interactive: true, selector: nil, maxElements: 100, firstElementID: 101))
        #expect(second["generation"] as? String == generation)
        let secondText = try #require(second["text"] as? String)
        #expect(secondText.contains(#"[@e101] button "Publish""#))
        #expect(secondText.contains(#"[@e1] textbox"#))

        // The removed element's ref is stale and never resolves to another element.
        let removed = try await page.run(CLIControlPageScripts.resolveElementScript(ref: "@e7", selector: nil))
        #expect(removed["error"] as? String == "stale_ref")
        let wrongGeneration = try await page.run(CLIControlPageScripts.resolveElementScript(ref: "@e1", selector: nil, expectedGeneration: "other"))
        #expect(wrongGeneration["error"] as? String == "stale_ref")
        let resolved = try await page.run(CLIControlPageScripts.resolveElementScript(ref: "@e1", selector: nil, expectedGeneration: generation))
        #expect(resolved["isInput"] as? Bool == true)
        #expect((resolved["width"] as? Double ?? 0) > 0)
        #expect(try await page.run(CLIControlPageScripts.resolveElementScript(ref: nil, selector: "#missing"))["error"] as? String == "not_found")

        // Fill through the native setter, select by label, toggle a checkbox, prepare for insertion.
        #expect(try await page.run(CLIControlPageScripts.prepareFillScript(ref: "@e1", selector: nil, value: "notes", useNativeSetter: true))["filled"] as? Bool == true)
        #expect(try await page.run(CLIControlPageScripts.readValueScript(ref: "@e1", selector: nil))["value"] as? String == "notes")
        #expect(try await page.run(CLIControlPageScripts.prepareFillScript(ref: nil, selector: "#s", value: "Beta", useNativeSetter: true))["filled"] as? Bool == true)
        #expect(try await page.value(#"document.getElementById("s").value"#) as? String == "b")
        #expect(try await page.run(CLIControlPageScripts.prepareFillScript(ref: nil, selector: "#c", value: "true", useNativeSetter: true))["checked"] as? Bool == true)
        let insert = try await page.run(CLIControlPageScripts.prepareFillScript(ref: "@e1", selector: nil, value: "x", useNativeSetter: false))
        #expect(insert["needsInsert"] as? Bool == true)
        #expect(try await page.run(CLIControlPageScripts.readValueScript(ref: "@e1", selector: nil))["value"] as? String == "")

        let wait = try await page.run(CLIControlPageScripts.waitCheckScript(selector: "h1", text: "Release"))
        #expect(wait["ready"] as? Bool == true && wait["selector"] as? Bool == true && wait["text"] as? Bool == true)
        #expect(try await page.run(CLIControlPageScripts.waitCheckScript(selector: "#nope", text: "absent"))["selector"] as? Bool == false)

        // A new document invalidates every earlier ref.
        try await page.replace("<html><body><button>Other</button></body></html>")
        let stale = try await page.run(CLIControlPageScripts.resolveElementScript(ref: "@e1", selector: nil))
        #expect(stale["error"] as? String == "stale_ref")
        let fresh = try await page.run(CLIControlPageScripts.snapshotScript(interactive: false, selector: nil, maxElements: 100, firstElementID: 201))
        #expect((fresh["text"] as? String)?.contains(#"[@e201] button "Other""#) == true)
        #expect(fresh["generation"] as? String != generation)
        let stillStale = try await page.run(CLIControlPageScripts.resolveElementScript(ref: "@e1", selector: nil))
        #expect(stillStale["error"] as? String == "stale_ref")
    }
}

// MARK: - Test helpers

/// A blocking Unix socket client; every blocking call runs off the main actor.
final class TestClient: @unchecked Sendable {
    let fd: Int32
    private var buffer = Data()

    init(path: String) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        try CLIControlSocketServer.withSocketAddress(path) { address, length in
            guard connect(fd, address, length) == 0 else { throw CLIControlServerError.system("connect", errno: errno) }
        }
    }

    deinit { close(fd) }

    func exchange(_ lines: [Data], expect: Int? = nil) async throws -> [CLIControlResponse] {
        try await Task.detached { [self] in
            for line in lines {
                var payload = line
                payload.append(0x0A)
                _ = payload.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            }
            var responses: [CLIControlResponse] = []
            while responses.count < (expect ?? lines.count), let line = readLine() {
                responses.append(try CLIControlWire.decodeLine(CLIControlResponse.self, from: line))
            }
            return responses
        }.value
    }

    func readsEOF() async throws -> Bool {
        await Task.detached { [self] in readLine(timeout: 5) == nil && buffer.isEmpty }.value
    }

    private func readLine(timeout: Int32 = 20) -> Data? {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                return line
            }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, timeout * 1000) > 0 else { return nil }
            var chunk = [UInt8](repeating: 0, count: 65_536)
            let count = read(fd, &chunk, chunk.count)
            guard count > 0 else { return nil }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }
}

/// A WKWebView document for running page scripts against a real DOM.
@MainActor
final class ScriptPage: NSObject, WKNavigationDelegate {
    let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    private var loaded: CheckedContinuation<Void, Error>?

    static func load(_ html: String) async throws -> ScriptPage {
        let page = ScriptPage()
        page.webView.navigationDelegate = page
        try await page.replace(html)
        return page
    }

    func replace(_ html: String) async throws {
        try await withCheckedThrowingContinuation { continuation in
            loaded = continuation
            webView.loadHTMLString(html, baseURL: URL(string: "https://example.test/"))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume(); loaded = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loaded?.resume(throwing: error); loaded = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loaded?.resume(throwing: error); loaded = nil
    }

    func run(_ script: String) async throws -> [String: Any] {
        try await value(script) as? [String: Any] ?? [:]
    }

    func value(_ script: String) async throws -> Any? {
        try await webView.evaluateJavaScript(script)
    }
}
