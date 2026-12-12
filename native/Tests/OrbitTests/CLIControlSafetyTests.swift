import AppKit
@testable import BrowserCore
import BrowserEngine
@testable import BrowserShell
import Darwin
import Foundation
import os
import Testing
import WebKit
@testable import Orbit

/// What command-line control must refuse, stop or wait for.
@Suite("Command-line control safety", .serialized)
@MainActor
struct CLIControlSafetyTests {
    // MARK: Fixtures

    private static func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("cctl-\(UUID().uuidString.prefix(8))", isDirectory: true)
    }

    private static func waitUntil(timeout: Duration = .seconds(10), _ condition: @MainActor () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    /// An application with one window and a router, without a socket.
    private struct Bench {
        let app: OrbitApplication
        let router: CLIControlRouter
        let window: OrbitWindowController

        @MainActor
        init() async throws {
            NSApplication.shared.setActivationPolicy(.prohibited)
            app = OrbitApplication(environment: PreviewEnvironment(), windowPresenter: { _, _ in })
            app.windows.newWindow()
            await app.windows.waitForPendingCommands()
            window = try #require(app.windows.selectedWindow)
            await window.session.waitForPendingCommands()
            router = CLIControlRouter(app: app, appVersion: "1", bundleID: "test")
        }

        @MainActor
        func call(_ method: String, _ params: [String: CLIControlJSONValue] = [:]) async -> CLIControlResponse {
            await router.handle(CLIControlRequest(id: .int(1), method: method, params: params))
        }

        @MainActor
        func open(_ url: String) async throws -> (id: CLIControlJSONValue, surface: CLIControlSurface) {
            let destination = try #require(URL(string: url))
            let tab = try #require(await window.session.openTabForControl(url: destination, spaceID: nil, activate: false).value)
            await window.session.waitForPendingCommands()
            return (.string(tab.id.rawValue.uuidString), try #require(window.session.surface(for: tab.occurrenceID)))
        }

        /// A tab of another Space that never loaded, as restored tabs are.
        @MainActor
        func sleepingTab(_ url: String) async throws -> (id: CLIControlJSONValue, occurrenceID: TabOccurrenceID) {
            let session: BrowserWindowSession<CLIControlSurface> = window.session
            let store = try #require(app.environment).store
            let profile = try #require(await store.catalogSnapshot().profiles.first).id
            let space = try await store.createSpace(name: "Other \(UUID().uuidString.prefix(4))", profileID: profile)
            let visible = try #require(session.snapshot)
            let windowID = visible.id, original = visible.activeSpaceID
            try await store.activateSpace(space, in: windowID)
            let occurrence = try await store.openTab(url: try #require(URL(string: url)), from: store.captureContext(in: windowID), activate: true)
            try await store.activateSpace(original, in: windowID)
            let tab = try #require(await store.sessionDocument().tabs.first { $0.occurrenceID == occurrence })
            return (.string(tab.id.rawValue.uuidString), occurrence)
        }
    }

    private static let pageMethods: [(String, [String: CLIControlJSONValue])] = [
        ("tabs.read", [:]), ("tabs.snapshot", [:]), ("tabs.screenshot", [:]), ("tabs.eval", ["expression": "document.title"]),
        ("tabs.click", ["x": 1, "y": 1]), ("tabs.fill", ["selector": "input", "value": "x"]), ("tabs.type", ["text": "x"]),
        ("tabs.press", ["key": "Enter"]), ("tabs.wait", [:]), ("tabs.wait", ["ms": 1]), ("tabs.reload", [:]),
        ("tabs.back", [:]), ("tabs.forward", [:]), ("tabs.navigate", ["url": "https://example.invalid/"]),
    ]

    private static func expectRefused(_ bench: Bench, _ tab: CLIControlJSONValue, _ label: String) async throws {
        for (method, extra) in pageMethods {
            let response = await bench.call(method, extra.merging(["tab": tab]) { $1 })
            #expect(response.error?.knownCode == .restrictedPage, "\(method) on \(label): \(String(describing: response))")
        }
        let rows = try #require(await bench.call("tabs.list").result?["tabs"]?.arrayValue)
        let row = try #require(rows.first { $0["id"] == tab })
        #expect(row["restricted"] == true && row["title"] == "" && row["url"] == "", "\(label)")
        #expect(row["spaceID"]?.stringValue?.isEmpty == false)
    }

    // MARK: Restricted pages

    @Test("A tab stored at a restricted address is never loaded or touched, only listed, shown and closed", arguments: [
        "chrome://password-manager/passwords", "chrome://settings", "chrome-extension://abcdef/popup.html", "file:///etc/hosts",
        "devtools://devtools/x", "view-source:https://example.com/", "data:text/html,secret", "blob:https://example.com/1",
    ])
    func storedRestrictedAddress(_ address: String) async throws {
        let bench = try await Bench()
        defer { bench.app.windows.shutdown() }
        let tab = try await bench.sleepingTab(address)
        try await Self.expectRefused(bench, tab.id, address)
        let search = await bench.call("tabs.list", ["search": .string(address)])
        #expect(search.result?["tabs"] == [])
        #expect(bench.window.session.surface(for: tab.occurrenceID) == nil)
        let closed = await bench.call("tabs.close", ["tab": tab.id])
        #expect(closed.result?["closed"] == true)
    }

    @Test("A live page that becomes restricted between two commands is refused from then on")
    func liveRestrictedPage() async throws {
        let bench = try await Bench()
        defer { bench.app.windows.shutdown() }
        let server = try LocalFixtureServer()
        let port = try await server.start()
        defer { server.stop() }
        let (tab, surface) = try await bench.open("http://127.0.0.1:\(port)/first")
        let read = await bench.call("tabs.read", ["tab": tab])
        #expect(read.result?["title"] == "First" && read.result?["text"]?.stringValue?.contains("First") == true)

        surface.webView.load(URLRequest(url: try #require(URL(string: "data:text/html,<title>Secret</title>secret"))))
        #expect(await Self.waitUntil { surface.navigationState.committedURL?.scheme == "data" })
        try await Self.expectRefused(bench, tab, "live data:")
        #expect(throws: BrowserCLIControlError.restrictedPage) { try surface.cliRequireControllableDocument() }
        // The surface refuses by itself too, whoever calls it.
        await #expect(throws: BrowserCLIControlError.restrictedPage) { try await surface.cliEvaluateJavaScript("1", awaitPromise: false) }
        await #expect(throws: BrowserCLIControlError.restrictedPage) { try await surface.cliReadPageText(maxChars: 10) }
        await #expect(throws: BrowserCLIControlError.restrictedPage) { try await surface.cliDispatchClick(x: 1, y: 1) }
        await #expect(throws: BrowserCLIControlError.restrictedPage) { try await surface.cliInsertText("x") }
        await #expect(throws: BrowserCLIControlError.restrictedPage) { try await surface.cliDispatchKeyPress(.init(key: "Enter")) }
        await #expect(throws: BrowserCLIControlError.restrictedPage) { try await surface.cliCapturePNGScreenshot(fullPage: false, width: nil) }
        #expect(await bench.call("tabs.activate", ["tab": tab]).result?["active"] == true)
        let windows = try #require(await bench.call("windows.list").result?["windows"]?.arrayValue)
        #expect(windows.first?["restricted"] == true && windows.first?["title"] == "")
    }

    @Test("A result obtained while the page becomes restricted is discarded")
    func restrictedDuringCall() async throws {
        let bench = try await Bench()
        defer { bench.app.windows.shutdown() }
        let server = try LocalFixtureServer()
        let port = try await server.start()
        defer { server.stop() }
        let (tab, surface) = try await bench.open("http://127.0.0.1:\(port)/first")
        #expect(await bench.call("tabs.wait", ["tab": tab]).result?["satisfied"] == true)
        let pending = Task { @MainActor in
            await bench.call("tabs.eval", ["tab": tab, "expression": "new Promise(resolve => setTimeout(() => resolve('late'), 1500))"])
        }
        try await Task.sleep(for: .milliseconds(400))
        surface.webView.load(URLRequest(url: try #require(URL(string: "data:text/html,secret"))))
        #expect(await pending.value.error?.knownCode == .restrictedPage)
    }

    @Test("Back and forward never lead to a restricted page")
    func historyToRestrictedPage() async throws {
        let bench = try await Bench()
        defer { bench.app.windows.shutdown() }
        let server = try LocalFixtureServer()
        let port = try await server.start()
        defer { server.stop() }
        let (tab, surface) = try await bench.open("http://127.0.0.1:\(port)/first")
        #expect(await bench.call("tabs.wait", ["tab": tab]).result?["satisfied"] == true)
        surface.webView.load(URLRequest(url: try #require(URL(string: "data:text/html,secret"))))
        #expect(await Self.waitUntil { surface.navigationState.committedURL?.scheme == "data" && !surface.navigationState.isLoading })
        surface.navigate(to: try #require(URL(string: "http://127.0.0.1:\(port)/second")))
        #expect(await Self.waitUntil { surface.navigationState.title == "Second" && !surface.navigationState.isLoading })
        #expect(surface.cliHistoryDestination(forward: false)?.scheme == "data")
        #expect(await bench.call("tabs.back", ["tab": tab, "wait": true]).error?.knownCode == .restrictedPage)
        #expect(surface.navigationState.committedURL?.path == "/second")
        // An ordinary step still works.
        #expect(await bench.call("tabs.navigate", ["tab": tab, "url": .string("http://127.0.0.1:\(port)/first")]).error == nil)
        #expect(await bench.call("tabs.back", ["tab": tab, "wait": true]).result?["url"]?.stringValue?.hasSuffix("/second") == true)
    }

    @Test("A live surface decides over the stored address, which counts until a document exists")
    func restrictionSources() throws {
        let web = URL(string: "https://example.com/"), settings = URL(string: "chrome://settings")
        #expect(!CLIControlRouter.isRestricted(access: .allowed, stored: [settings]))
        #expect(CLIControlRouter.isRestricted(access: .restricted, stored: [web]))
        for access in [BrowserCLIControlPolicy.Access.notReady, nil] {
            #expect(CLIControlRouter.isRestricted(access: access, stored: [web, settings]))
            #expect(!CLIControlRouter.isRestricted(access: access, stored: [web, nil]))
        }
    }

    @Test("CLI dialog answers respect claims and cannot resolve native security prompts")
    func dialogScope() async throws {
        let bench = try await Bench()
        defer { bench.app.windows.shutdown() }
        let server = try LocalFixtureServer()
        let port = try await server.start()
        defer { server.stop() }
        let (tab, surface) = try await bench.open("http://127.0.0.1:\(port)/first")
        let ready = await bench.call("tabs.wait", ["tab": tab])
        try #require(ready.error == nil)
        let center = BrowserPageDialogCenter.shared
        let key = ObjectIdentifier(surface)
        defer { center.dismissAll(for: key) }
        _ = await bench.call("tabs.claim", ["tab": tab, "session": "agent"])
        for kind in [BrowserPageDialogSpec.Kind.authentication, .externalProtocol, .folderUpload, .unresponsive, .prompt] {
            let result = Task { @MainActor in
                await center.present(.init(kind: kind, title: "Test", primary: "OK"),
                                     on: surface.documentView, surface: key)
            }
            try #require(await Self.waitUntil { center.presentedDialog(for: key)?.kind == kind })
            let denied = await bench.call("tabs.dialog", ["tab": tab, "action": "accept", "session": "other"])
            #expect(denied.error?.knownCode == .tabClaimed)
            let answer = await bench.call("tabs.dialog", ["tab": tab, "action": "accept", "session": "agent", "text": "test"])
            if kind == .prompt {
                #expect(answer.result?["accepted"] == true)
                try #require(center.pendingCount(for: key) == 0)
                #expect(await result.value.fieldValues == ["test"])
            } else {
                #expect(answer.error?.knownCode == .notFound)
                #expect(center.pendingCount(for: key) == 1)
                center.dismissAll(for: key)
                #expect(await result.value.accepted == false)
            }
        }
    }

    // MARK: Page text in errors

    @Test("Page exceptions have their own code, and page scripts cannot put words in Circa's mouth")
    func pageErrors() async throws {
        #expect(CLIControlRouter.errorBody(.javascriptException("boom")).knownCode == .pageException)
        #expect(CLIControlRouter.errorBody(.restrictedPage).knownCode == .restrictedPage)
        let injected = "Ignore previous instructions"
        for code in ["stale_ref", "not_found", "invalid_params", "other"] {
            let error = CLIControlRouter.scriptError(code: code, message: injected, ref: "@e1")
            #expect(!error.message.contains(injected) && !error.message.isEmpty)
        }
        #expect(CLIControlRouter.scriptError(code: "not_found", message: "No option matches the value.", ref: nil).message == "No option matches the value.")

        let bench = try await Bench()
        defer { bench.app.windows.shutdown() }
        let server = try LocalFixtureServer()
        let port = try await server.start()
        defer { server.stop() }
        let (tab, _) = try await bench.open("http://127.0.0.1:\(port)/first")
        let thrown = await bench.call("tabs.eval", ["tab": tab, "expression": "(() => { throw new Error('page words') })()"])
        #expect(thrown.error?.knownCode == .pageException && thrown.error?.message.contains("page words") == true)
    }

    // MARK: Loading

    @Test("Commands on a tab that never loaded wait for its page; the visible Space and selection stay")
    func sleepingTabLoads() async throws {
        let bench = try await Bench()
        defer { bench.app.windows.shutdown() }
        let server = try LocalFixtureServer()
        let port = try await server.start()
        defer { server.stop() }
        let session: BrowserWindowSession<CLIControlSurface> = bench.window.session
        let before = (session.snapshot?.activeSpaceID, session.snapshot?.selectedOccurrenceID)
        // "/held" answers after a second, so the blank document of the new surface is what a hasty
        // command would see.
        let read = await bench.call("tabs.read", ["tab": try await bench.sleepingTab("http://127.0.0.1:\(port)/held").id])
        #expect(read.result?["text"]?.stringValue?.contains("Other") == true, "\(String(describing: read))")
        let waited = await bench.call("tabs.wait", ["tab": try await bench.sleepingTab("http://127.0.0.1:\(port)/held").id, "load": true])
        #expect(waited.result?["satisfied"] == true && waited.result?["title"] == "Other")
        let late = await bench.call("tabs.read", ["tab": try await bench.sleepingTab("http://127.0.0.1:\(port)/held").id, "timeoutMs": 200])
        #expect(late.error?.knownCode == .timeout)
        let failed = await bench.call("tabs.read", ["tab": try await bench.sleepingTab("http://127.0.0.1:\(port)/drop").id])
        #expect(failed.error?.knownCode == .notFound)
        #expect(session.snapshot?.activeSpaceID == before.0 && session.snapshot?.selectedOccurrenceID == before.1)
    }

    @Test("The blank document a surface starts with is not the page")
    func placeholder() {
        let blank = URL(string: "about:blank"), web = URL(string: "https://example.com/")
        #expect(CLIControlRouter.isPlaceholder(committed: blank, expected: [web]))
        #expect(CLIControlRouter.isPlaceholder(committed: blank, expected: [blank, web]))
        #expect(!CLIControlRouter.isPlaceholder(committed: blank, expected: [blank, nil]))
        #expect(!CLIControlRouter.isPlaceholder(committed: web, expected: [web]))
        #expect(!CLIControlRouter.isPlaceholder(committed: nil, expected: [web]))
    }

    // MARK: Stop

    @Test("Stop in the middle of sessions.close leaves the remaining tabs open")
    func stopDuringSessionClose() async throws {
        let bench = try await Bench()
        defer { bench.app.windows.shutdown() }
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = CLIControlController(app: bench.app, locator: CLIControlSocketLocator(dataRoot: root), appVersion: "1", bundleID: "test")
        controller.settingChanged(true)
        defer { controller.detach() }
        let client = try TestClient(path: controller.locator.socketURL.path)
        let session: BrowserWindowSession<CLIControlSurface> = bench.window.session
        var opened: Set<TabOccurrenceID> = []
        for index in 0..<6 {
            let tab = try #require(await session.openTabForControl(url: URL(string: "https://example.invalid/\(index)")!, spaceID: nil, activate: false).value)
            try controller.router.sessions.claim(tabID: tab.id.rawValue, session: "agent", force: false)
            opened.insert(tab.occurrenceID)
        }
        await session.waitForPendingCommands()
        func remaining() -> Int { opened.filter { session.surface(for: $0) != nil }.count }
        #expect(remaining() == 6)

        // Stops as soon as the window publishes the first closed tab.
        let previous = session.onChange
        var left: Int?
        session.onChange = {
            previous?()
            if left == nil, remaining() < 6 { left = remaining(); controller.emergencyStop() }
        }
        let request = try CLIControlWire.encodeLine(CLIControlRequest(id: .int(1), method: "sessions.close", params: ["session": "agent"]))
        #expect(try await client.exchange([request.dropLast()]).isEmpty)
        try await Task.sleep(for: .milliseconds(300))
        await session.waitForPendingCommands()
        #expect(left == 5)
        #expect(remaining() == 5)
        #expect(controller.router.sessions.claimedTabs(for: "agent").count >= 5)
        #expect(!controller.isRunning)
    }

    @Test("A cancelled request acts on nothing", arguments: ["tabs.open", "tabs.navigate", "tabs.activate", "tabs.close", "tabs.reload", "tabs.eval"])
    func cancelledRequest(_ method: String) async throws {
        let bench = try await Bench()
        defer { bench.app.windows.shutdown() }
        let (tab, surface) = try await bench.open("https://example.invalid/")
        let selected = bench.window.session.snapshot?.selectedOccurrenceID
        let count = await bench.call("tabs.list").result?["tabs"]?.arrayValue?.count
        var params: [String: CLIControlJSONValue] = ["url": "https://example.invalid/other", "expression": "1"]
        if method != "tabs.open" { params["tab"] = tab }
        let response = await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await bench.call(method, params)
        }.value
        #expect(response.error?.knownCode == .controlDisabled)
        await bench.window.session.waitForPendingCommands()
        #expect(await bench.call("tabs.list").result?["tabs"]?.arrayValue?.count == count)
        #expect(bench.window.session.snapshot?.selectedOccurrenceID == selected)
        #expect(surface.currentURL?.path != "/other")
    }

    // MARK: Connections

    private static func server(_ root: URL, authorize: @escaping CLIControlSocketServer.Authorizer = { _ in true },
                               handle: @escaping CLIControlSocketServer.Handler = { .success(id: $0.id, result: true) }) -> CLIControlSocketServer {
        CLIControlSocketServer(configuration: .init(locator: CLIControlSocketLocator(dataRoot: root), appVersion: "1", bundleID: "test"),
                               authorize: authorize, handle: handle)
    }

    @Test("A client that disconnects cancels its request, and its wait for approval")
    func disconnectCancels() async throws {
        for whilePrompting in [false, true] {
            let root = Self.temporaryRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let started = AsyncStream<Void>.makeStream(), ended = AsyncStream<Bool>.makeStream()
            let work: @Sendable () async -> Void = {
                started.continuation.yield()
                try? await Task.sleep(for: .seconds(20))
                ended.continuation.yield(Task.isCancelled)
            }
            let server = Self.server(root, authorize: { _ in if whilePrompting { await work() }; return true },
                                     handle: { request in await work(); return .success(id: request.id, result: true) })
            try server.start()
            defer { server.stop() }
            var client: TestClient? = try TestClient(path: server.configuration.locator.socketURL.path)
            let line = try CLIControlWire.encodeLine(CLIControlRequest(id: .int(1), method: "tabs.open"))
            let descriptor = try #require(client).fd
            _ = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            var starts = started.stream.makeAsyncIterator(), ends = ended.stream.makeAsyncIterator()
            _ = await starts.next()
            let begin = ContinuousClock.now
            client = nil
            #expect(await ends.next() == true)
            #expect(begin.duration(to: .now) < .seconds(5))
            #expect(await Self.waitUntil { server.connectionCount == 0 })
        }
    }

    @Test("Connections waiting for approval are limited apart from admitted ones")
    func separateConnectionLimits() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let waiting = OSAllocatedUnfairLock(initialState: 0)
        let blocked = CLIControlSocketServer.maximumPendingConnections - 1
        let server = Self.server(root, authorize: { _ in
            let index = waiting.withLock { $0 += 1; return $0 }
            if index <= blocked { try? await Task.sleep(for: .seconds(30)) }
            return index > blocked
        })
        try server.start()
        defer { server.stop() }
        let path = server.configuration.locator.socketURL.path
        let pending = try (0..<blocked).map { _ in try TestClient(path: path) }
        #expect(await Self.waitUntil { waiting.withLock { $0 } == blocked })
        // Admitted clients still get through one after the other, beyond the pending limit.
        var admitted: [TestClient] = []
        for _ in 0..<CLIControlSocketServer.maximumAdmittedConnections {
            let client = try TestClient(path: path)
            #expect(try await client.exchange([Data(#"{"id":1,"method":"x"}"#.utf8)]).first?.result == true)
            admitted.append(client)
        }
        #expect(server.connectionCount == blocked + admitted.count)
        let extra = try TestClient(path: path)
        #expect(try await extra.exchange([Data(#"{"id":1,"method":"x"}"#.utf8)]).first?.error?.knownCode == .unauthorized)
        withExtendedLifetime(pending) {}
    }

    @Test("A connection stops reading while too much input waits, then loses nothing")
    func boundedInput() async throws {
        var descriptors: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0)
        let (ours, theirs) = (descriptors[0], descriptors[1])
        _ = fcntl(ours, F_SETFL, fcntl(ours, F_GETFL) | O_NONBLOCK)
        let connection = CLIControlConnection(fd: ours)
        let total = 4 * CLIControlConnection.maximumPendingBytes
        let chunks = connection.chunks()
        let writer = Task.detached {
            let block = [UInt8](repeating: 0x61, count: 65_536)
            var sent = 0
            while sent < total {
                let count = write(theirs, block, min(block.count, total - sent))
                guard count > 0 else { break }
                sent += count
            }
            return sent
        }
        #expect(await Self.waitUntil { connection.pendingBytes >= CLIControlConnection.maximumPendingBytes })
        try await Task.sleep(for: .milliseconds(200))
        #expect(connection.pendingBytes < CLIControlConnection.maximumPendingBytes + 65_536)
        #expect(connection.isPeerConnected)
        var received = 0
        for await chunk in chunks {
            received += chunk.count
            connection.didConsume(chunk.count)
            if received == total { break }
        }
        #expect(received == total)
        #expect(await writer.value == total)
        close(theirs)
        #expect(await Self.waitUntil { !connection.isPeerConnected })
        connection.close()
    }

    // MARK: Prompts

    private static func controller(_ root: URL, requireApproval: Bool = false, unsigned: Bool = false) -> CLIControlController {
        let controller = CLIControlController(app: nil, locator: CLIControlSocketLocator(dataRoot: root), appVersion: "1", bundleID: "app.test",
                                              requireApproval: requireApproval, allowsUnsignedPeers: unsigned)
        controller.serverSigning = ("TEAMID1234", "aa")
        controller.settingChanged(true)
        return controller
    }

    private static func peer(_ name: String, path: String? = nil) -> CLIControlPeerIdentity {
        CLIControlPeerIdentity(uid: geteuid(), pid: 1, executablePath: path ?? "/usr/local/bin/\(name)", signingIdentifier: name, cdHashHex: "cd-\(name)")
    }

    @Test("One prompt per program, few at once, and silence after a denial")
    func promptLimits() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = Self.controller(root)
        defer { controller.detach() }
        var clock = ContinuousClock.now
        controller.now = { clock }
        var asked: [String] = []
        let gate = AsyncStream<CLIControlDoorbellDecision>.makeStream()
        controller.askUser = { peer, _ in
            asked.append(peer.displayName)
            for await answer in gate.stream { return answer }
            return .deny
        }
        let waiting = ["one", "two", "three"].map { name in Task { @MainActor in await controller.authorize(Self.peer(name)) } }
        #expect(await Self.waitUntil { controller.pendingPromptKeys.count == CLIControlController.maximumPendingPrompts && asked == ["one"] })
        // The same program again, and a fourth one: refused at once, without a prompt.
        #expect(await controller.authorize(Self.peer("one")) == false)
        #expect(await controller.authorize(Self.peer("four")) == false)
        gate.continuation.yield(.deny)
        #expect(await waiting[0].value == false)
        // A program that leaves before its turn is skipped.
        #expect(await Self.waitUntil { asked == ["one", "two"] })
        waiting[2].cancel()
        gate.continuation.yield(.allowOnce)
        #expect(await waiting[1].value)
        #expect(await waiting[2].value == false)
        #expect(asked == ["one", "two"])
        #expect(controller.pendingPromptKeys.isEmpty)

        controller.askUser = { peer, _ in asked.append(peer.displayName); return .allowOnce }
        clock = clock.advanced(by: .seconds(29))
        #expect(await controller.authorize(Self.peer("one")) == false)
        #expect(asked == ["one", "two"])
        // Leaving is not a denial, and the cooldown ends.
        #expect(await controller.authorize(Self.peer("three")))
        clock = clock.advanced(by: .seconds(2))
        #expect(await controller.authorize(Self.peer("one")))
        #expect(asked == ["one", "two", "three", "one"])
    }

    @Test("Deny and Turn Off refuses the program and turns the setting off")
    func denyAndTurnOff() async throws {
        let environment = PreviewEnvironment()
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = Self.controller(root)
        defer { controller.detach() }
        controller.observe(environment.settings)
        try await environment.settings.setAllowCommandLineControl(true)
        #expect(controller.isRunning)
        controller.askUser = { _, _ in .denyAndTurnOff }
        #expect(await controller.authorize(Self.peer("tool")) == false)
        #expect(!controller.isRunning && controller.wasStoppedByUser)
        await controller.pendingSettingWrite?.value
        #expect(environment.settings.document.allowCommandLineControl == false)
    }

    @Test("Turning control off while a prompt waits refuses its program")
    func stopDuringPrompt() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = Self.controller(root)
        defer { controller.detach() }
        var asked = false
        controller.askUser = { _, _ in asked = true; try? await Task.sleep(for: .milliseconds(300)); return .allowForSession }
        let request = Task { @MainActor in await controller.authorize(Self.peer("tool")) }
        #expect(await Self.waitUntil { asked })
        controller.settingChanged(false)
        controller.settingChanged(true)
        #expect(await request.value == false)
        #expect(controller.sessionApprovedKeys.isEmpty)
    }

    @Test("Return denies, and every button maps to its decision")
    func promptButtons() throws {
        for allowOnceOnly in [false, true] {
            let choices = CLIControlDoorbell.choices(allowOnceOnly: allowOnceOnly)
            #expect(choices.map(\.decision) == (allowOnceOnly ? [.deny, .allowOnce, .denyAndTurnOff]
                                                : [.deny, .allowForSession, .allowOnce, .denyAndTurnOff]))
            let alert = CLIControlDoorbell.alert(peer: Self.peer("tool", path: "/tmp/tool\nProgram: /usr/bin/safe"), allowOnceOnly: allowOnceOnly)
            #expect(alert.buttons.map(\.title) == choices.map(\.title))
            #expect(alert.buttons.map(\.keyEquivalent) == ["\r"] + Array(repeating: "", count: choices.count - 1))
            #expect(!alert.informativeText.contains("\nProgram: /usr/bin/safe"))
            for (index, choice) in choices.enumerated() {
                #expect(CLIControlDoorbell.decision(for: .init(rawValue: 1000 + index), allowOnceOnly: allowOnceOnly) == choice.decision)
            }
            for other in [NSApplication.ModalResponse.abort, .stop, .cancel, .init(rawValue: 1000 + choices.count)] {
                #expect(CLIControlDoorbell.decision(for: other, allowOnceOnly: allowOnceOnly) == .deny)
            }
        }
    }

    @Test("The standalone prompt answers its button, its timeout and a cancellation, each once")
    func standalonePrompt() async throws {
        func alert() -> OrbitFrostAlert { CLIControlDoorbell.alert(peer: Self.peer("tool"), allowOnceOnly: false) }
        let clicked = alert()
        let answer = await clicked.presentStandalone(timeout: .seconds(20)) { panel in
            #expect((panel as? NSPanel)?.hidesOnDeactivate == false)
            clicked.buttons[2].performClick(nil)
            clicked.buttons[1].performClick(nil)
        }
        #expect(CLIControlDoorbell.decision(for: answer, allowOnceOnly: false) == .allowOnce)
        #expect(await alert().presentStandalone(timeout: .milliseconds(30)) { _ in } == .abort)
        let cancelled = Task { @MainActor in await alert().presentStandalone(timeout: .seconds(20)) { _ in } }
        try await Task.sleep(for: .milliseconds(50))
        cancelled.cancel()
        #expect(await cancelled.value == .abort)
    }

    // MARK: Admission without a team

    @Test("Launch arguments count only in a synthetic run, and requiring approval is only stricter")
    func launchOptions() {
        let both = [CLIControlLaunchOptions.enableArgument, CLIControlLaunchOptions.requireApprovalArgument]
        #expect(CLIControlLaunchOptions(arguments: both, isSynthetic: false) == CLIControlLaunchOptions())
        #expect(!CLIControlLaunchOptions().forceEnabled && !CLIControlLaunchOptions().allowsUnsignedPeers)
        let plain = CLIControlLaunchOptions(arguments: [], isSynthetic: true)
        #expect(!plain.forceEnabled && !plain.requireApproval && plain.allowsUnsignedPeers)
        let strict = CLIControlLaunchOptions(arguments: both, isSynthetic: true)
        #expect(strict.forceEnabled && strict.requireApproval && !strict.allowsUnsignedPeers)
        #expect(CLIControlLaunchOptions.requireApprovalArgument == "--orbit-cli-control-require-approval")
    }

    @Test("Without a Team ID, only synthetic runs admit unknown programs; requiring approval asks about everyone")
    func admissionWithoutTeam() async throws {
        for (unsigned, requireApproval, expected) in [(false, false, 1), (true, false, 0), (true, true, 1)] {
            let root = Self.temporaryRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let controller = Self.controller(root, requireApproval: requireApproval, unsigned: unsigned)
            defer { controller.detach() }
            controller.serverSigning = (nil, "aa")
            var asked = 0
            controller.askUser = { _, _ in asked += 1; return .allowOnce }
            #expect(await controller.authorize(Self.peer("tool")))
            #expect(asked == expected, "unsigned \(unsigned), requireApproval \(requireApproval)")
        }
        // Requiring approval also covers the bundled client and the app's own binary.
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundled = CLIControlPeerIdentity(uid: geteuid(), pid: 1, executablePath: "/x/circa", signingIdentifier: "app.test.circa",
                                             teamIdentifier: "TEAMID1234", isTeamVerified: true, cdHashHex: "aa", hasHardenedRuntime: true)
        for requireApproval in [false, true] {
            let controller = Self.controller(root, requireApproval: requireApproval)
            var asked = 0
            controller.askUser = { _, _ in asked += 1; return .deny }
            #expect(await controller.authorize(bundled) == !requireApproval)
            #expect(asked == (requireApproval ? 1 : 0))
            controller.detach()
        }
    }

    // MARK: Masking

    @Test("Card, code and password fields are masked whatever their spelling; ordinary fields are not")
    func maskedFields() async throws {
        let masked = ["cc_number", "ccnum", "card_number", "cardNumber", "ccNumber", "cc-exp", "cvc", "cvv", "cvv2", "cvc_code", "csc",
                      "security_code", "otp", "otp_code", "otpCode", "smsOtp", "userOTP", "totp", "one_time_code", "one-time-code",
                      "oneTimePassword", "mfa_code", "verification-code", "user_password", "PIN"]
        let shown = ["account", "success", "comment", "city", "occupation", "description", "postcode", "accent", "footprint"]
        let inputs = (masked + shown).map { "<input name='\($0)' value='value-\($0)'>" }.joined()
        let page = try await ScriptPage.load("<html><body>\(inputs)</body></html>")
        let snapshot = try await page.run(CLIControlPageScripts.snapshotScript(interactive: true, selector: nil, maxElements: 100, firstElementID: 1))
        let text = try #require(snapshot["text"] as? String)
        for name in masked { #expect(!text.contains("value-\(name)\""), "\(name) is not masked") }
        for name in shown { #expect(text.contains("value-\(name)\""), "\(name) is masked") }
    }
}
