import AppKit
import BrowserCore
import BrowserEngine
import Darwin
import Foundation
import Testing
@testable import Orbit

@Suite("Command-line control indicator", .serialized)
@MainActor
struct CLIControlIndicatorTests {
    private static func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("cctl-\(UUID().uuidString.prefix(8))", isDirectory: true)
    }

    private static func controller(_ root: URL, app: OrbitApplication? = nil, forceEnabled: Bool = false) -> CLIControlController {
        let controller = CLIControlController(app: app, locator: CLIControlSocketLocator(dataRoot: root), appVersion: "1",
                                              bundleID: "test", forceEnabled: forceEnabled)
        controller.activityState.lingerDuration = .milliseconds(60)
        return controller
    }

    private static let peer = CLIControlPeerIdentity(uid: geteuid(), pid: 42, executablePath: "/usr/local/bin/agent-tool")

    private static func request(_ method: String, _ params: [String: CLIControlJSONValue]? = nil) -> CLIControlRequest {
        CLIControlRequest(id: .int(1), method: method, params: params)
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool, timeout: Duration = .seconds(3)) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    private static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    private static func makeApp() async throws -> OrbitApplication {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let app = OrbitApplication(environment: PreviewEnvironment(), windowPresenter: { _, _ in })
        app.windows.newWindow()
        await app.windows.waitForPendingCommands()
        let controller = try #require(app.windows.selectedWindow)
        await controller.session.waitForPendingCommands()
        return app
    }

    // MARK: Activity state

    @Test("Inventory requests never raise the indicator")
    func readOnlyRequests() async {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = Self.controller(root)
        defer { controller.detach() }
        for method in ["hello", "methods", "status", "spaces.list", "windows.list", "tabs.list", "sessions.list"] {
            _ = await controller.handle(Self.request(method), peer: Self.peer)
            #expect(!controller.activityState.isVisible, "\(method) raised the indicator")
        }
        #expect(controller.activityState.callerName == nil)
        #expect(controller.activityState.activeMutatingCount == 0)
    }

    @Test("Reading a page raises the indicator although it changes nothing")
    func pageReads() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = Self.controller(root)
        defer { controller.detach() }
        for method in ["tabs.read", "tabs.snapshot", "tabs.screenshot", "tabs.wait"] {
            controller.activityState.reset()
            _ = await controller.handle(Self.request(method), peer: Self.peer)
            #expect(controller.activityState.isVisible, "\(method) did not raise the indicator")
            #expect(controller.activityState.callerName == "agent-tool")
            #expect(try #require(CLIControlRouter.catalog.first { $0.name == method }).mutates == false)
        }
        for descriptor in CLIControlRouter.catalog where descriptor.mutates { #expect(CLIControlRouter.raisesIndicator(descriptor.name)) }
    }

    @Test("Mutating requests show the caller, then hide after the linger delay")
    func mutatingRequests() async {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = Self.controller(root)
        defer { controller.detach() }
        let state = controller.activityState
        for method in ["tabs.open", "spaces.activate", "tabs.click"] {
            _ = await controller.handle(Self.request(method, ["url": "https://example.invalid/"]), peer: Self.peer)
            #expect(state.isVisible, "\(method) did not raise the indicator")
            #expect(state.callerName == "agent-tool")
            #expect(state.activeMutatingCount == 0)
        }
        #expect(await Self.waitUntil { !state.isVisible })
        #expect(state.callerName == nil)
    }

    @Test("Overlapping mutations keep the pill until the last one lingers out; end is idempotent")
    func overlappingMutations() async throws {
        let state = CLIControlActivityState()
        state.lingerDuration = .milliseconds(60)
        let first = state.beginMutation(caller: "one")
        let second = state.beginMutation(caller: "two")
        #expect(state.activeMutatingCount == 2)
        state.endMutation(token: first)
        state.endMutation(token: first)
        #expect(state.activeMutatingCount == 1)
        try await Task.sleep(for: .milliseconds(150))
        #expect(state.isVisible)
        #expect(state.callerName == "two")
        state.endMutation(token: second)
        #expect(state.isVisible)
        // A new mutation during the linger cancels the hide.
        let third = state.beginMutation(caller: "three")
        try await Task.sleep(for: .milliseconds(150))
        #expect(state.isVisible)
        state.endMutation(token: third)
        #expect(await Self.waitUntil { !state.isVisible })
    }

    @Test("A mutation over the socket names the connected program")
    func socketPeerName() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = Self.controller(root)
        controller.activityState.lingerDuration = .seconds(30)
        controller.settingChanged(true)
        defer { controller.detach() }
        let client = try TestClient(path: controller.locator.socketURL.path)
        let read = try CLIControlWire.encodeLine(Self.request("tabs.list"))
        _ = try await client.exchange([read.dropLast()])
        #expect(!controller.activityState.isVisible)
        let open = try CLIControlWire.encodeLine(Self.request("tabs.open", ["url": "https://example.invalid/"]))
        _ = try await client.exchange([open.dropLast()])
        #expect(controller.activityState.isVisible)
        let caller = try #require(controller.activityState.callerName)
        #expect(!caller.isEmpty)
    }

    // MARK: Stop

    @Test("Stop drops the socket and clients at once, hides the pill, clears approvals and turns the setting off")
    func stopButton() async throws {
        let environment = PreviewEnvironment()
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = Self.controller(root)
        controller.activityState.lingerDuration = .seconds(30)
        controller.serverSigning = ("TEAMID1234", "aa")
        controller.askUser = { _, _ in .allowForSession }
        defer { controller.detach() }
        controller.observe(environment.settings)
        try await environment.settings.setAllowCommandLineControl(true)
        #expect(controller.isRunning)
        let tool = CLIControlPeerIdentity(uid: geteuid(), pid: 1, executablePath: "/usr/local/bin/agent",
                                          signingIdentifier: "dev.agent", teamIdentifier: "OTHERTEAM", cdHashHex: "bb")
        #expect(await controller.authorize(tool))
        #expect(!controller.sessionApprovedKeys.isEmpty)
        let client = try TestClient(path: controller.locator.socketURL.path)
        _ = await controller.handle(Self.request("tabs.open"), peer: Self.peer)
        #expect(controller.activityState.isVisible)

        controller.activityState.stopRequested()
        #expect(!controller.isRunning)
        #expect(!controller.activityState.isVisible)
        #expect(controller.activityState.callerName == nil)
        #expect(controller.sessionApprovedKeys.isEmpty)
        #expect(!Self.exists(controller.locator.socketURL.path))
        #expect(!Self.exists(controller.locator.metadataURL.path))
        #expect(try await client.readsEOF())
        await controller.pendingSettingWrite?.value
        #expect(environment.settings.document.allowCommandLineControl == false)
        #expect(!controller.isRunning)

        // Turning the setting on again serves control again.
        try await environment.settings.setAllowCommandLineControl(true)
        #expect(controller.isRunning)
    }

    @Test("Stop keeps a forced synthetic run stopped")
    func stopForcedSynthetic() {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = Self.controller(root, forceEnabled: true)
        controller.settingChanged(false)
        #expect(controller.isRunning)
        controller.activityState.stopRequested()
        #expect(controller.wasStoppedByUser)
        #expect(!controller.isRunning)
        controller.settingChanged(false)
        #expect(!controller.isRunning)
        controller.detach()
    }

    @Test("Stopping the server cancels in-flight requests and closes their clients")
    func stopCancelsInFlight() async throws {
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let started = AsyncStream<Void>.makeStream()
        let cancelled = AsyncStream<Bool>.makeStream()
        let server = CLIControlSocketServer(
            configuration: .init(locator: CLIControlSocketLocator(dataRoot: root), appVersion: "1", bundleID: "test"),
            authorize: { _ in true },
            handleWithPeer: { request, peer in
                started.continuation.yield()
                try? await Task.sleep(for: .seconds(30))
                cancelled.continuation.yield(Task.isCancelled)
                return .success(id: request.id, result: .string(peer.displayName))
            })
        try server.start()
        let client = try TestClient(path: server.configuration.locator.socketURL.path)
        var line = try CLIControlWire.encodeLine(Self.request("tabs.open"))
        if line.last != 0x0A { line.append(0x0A) }
        _ = line.withUnsafeBytes { write(client.fd, $0.baseAddress, $0.count) }
        var startedIterator = started.stream.makeAsyncIterator()
        _ = await startedIterator.next()
        let clock = ContinuousClock()
        let begin = clock.now
        server.stop()
        var cancelledIterator = cancelled.stream.makeAsyncIterator()
        #expect(await cancelledIterator.next() == true)
        #expect(try await client.readsEOF())
        #expect(begin.duration(to: clock.now) < .seconds(4))
        #expect(server.connectionCount == 0)
    }

    // MARK: Window hosting

    @Test("The pill shows on non-private windows only and passes clicks around it to the page")
    func windowHosting() async throws {
        let app = try await Self.makeApp()
        defer { app.windows.shutdown() }
        let root = Self.temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = Self.controller(root, app: app)
        controller.activityState.lingerDuration = .seconds(30)
        defer { controller.detach() }
        app.createPrivateCommandWindow()
        await app.waitForPrivateWindowCommands()
        await app.windows.waitForPendingCommands()
        let windows = Array(app.windows.windows.values)
        let regular = try #require(windows.first { !$0.isPrivateWindow })
        let privateWindow = try #require(windows.first { $0.isPrivateWindow })
        #expect(privateWindow.installCLIControlIndicator(controller.activityState) == nil)

        _ = await controller.handle(Self.request("tabs.open"), peer: Self.peer)
        let indicator = try #require(regular.cliControlIndicator)
        #expect(privateWindow.cliControlIndicator == nil)
        #expect(indicator.superview === regular.contentCard)
        #expect(regular.contentCard.subviews.last === indicator)
        #expect(!indicator.isHidden)
        #expect(indicator.accessibilityIdentifier() == "cli-control-indicator-pill")
        #expect(indicator.stopButton.accessibilityIdentifier() == "cli-control-stop-button")
        #expect(indicator.label.stringValue == uiFormat("Controlled by %@", "agent-tool"))
        // Installing again reuses the same pill.
        #expect(regular.installCLIControlIndicator(controller.activityState) === indicator)
        #expect(regular.contentCard.subviews.filter { $0 is CLIControlIndicatorView }.count == 1)

        regular.contentCard.layoutSubtreeIfNeeded()
        let frame = indicator.frame
        #expect(frame.width > 0 && frame.height > 0)
        let outside = NSPoint(x: frame.maxX + 40, y: frame.midY)
        #expect(indicator.hitTest(outside) == nil)
        #expect(indicator.hitTest(NSPoint(x: frame.minX + 4, y: frame.midY)) != nil)

        indicator.stopButton.performClick(nil)
        #expect(indicator.isHidden)
        #expect(!controller.isRunning)
        #expect(controller.wasStoppedByUser)
    }

    @Test("Without a caller name the pill reads as command-line control")
    func fallbackTitle() {
        #expect(CLIControlIndicatorView.title(for: nil) == uiText("Controlled from the command line"))
        #expect(CLIControlIndicatorView.title(for: "  ") == uiText("Controlled from the command line"))
        #expect(CLIControlIndicatorView.title(for: "agent") == uiFormat("Controlled by %@", "agent"))
        let view = CLIControlIndicatorView(state: CLIControlActivityState())
        #expect(view.isHidden)
    }
}
