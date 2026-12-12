import Foundation
import BrowserEngine
import OrbitChromiumBridge
import WebKitEngine

/// User-enabled CLI control. Every page operation passes `cliRequireDocument` (synchronous) and
/// `cliRequireWebDocument` (asks the page itself) before and after it reaches the document.
extension ChromiumSurface: BrowserCLIControlSurface {
    public func cliWakePage() throws -> Bool {
        guard !isDisposed else { throw BrowserEngineError.surfaceDisposed }
        guard webContent == nil else { throw Self.cliForeignContent }
        setPageFrozen(false)
        guard isSuspended else { return false }
        resumeDiscardedTab()
        guard !isSuspended else { throw BrowserCLIControlError.unavailable("The sleeping page could not be restored") }
        return true
    }

    public func cliShowsLoadError() async -> Bool {
        guard !isDisposed, webContent == nil, isBrowserCreated else { return false }
        let (ok, reply) = await devToolsCall("Page.getFrameTree", wakesPage: true)
        guard ok, let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any],
              let tree = object["frameTree"] as? [String: Any], let frame = tree["frame"] as? [String: Any] else { return false }
        return !((frame["unreachableUrl"] as? String) ?? "").isEmpty
            || (frame["url"] as? String)?.lowercased().hasPrefix("chrome-error:") == true
    }

    public func cliHistoryDestination(forward: Bool) -> URL? {
        if let webContent {
            if let url = webContent.surface.cliHistoryDestination(forward: forward) { return url }
            // Going back from the first such page shows the Chromium document underneath.
            return forward ? nil : chromiumNavigationState.committedURL
        }
        guard !isDisposed, isBrowserCreated else { return nil }
        var buffer = [CChar](repeating: 0, count: 8192)
        guard ACRHistoryURL(token, forward ? 1 : -1, &buffer, buffer.count) >= 0 else { return nil }
        return URL(string: String(nulTerminated: buffer))
    }

    public func cliEvaluateJavaScript(_ expression: String, awaitPromise: Bool) async throws -> BrowserCLIScriptResult {
        // V8's execution budget interrupts synchronous loops inside the renderer.
        // Cancelling the Swift continuation alone leaves that code running.
        let budget = BrowserCLIControlPolicy.evaluationTimeoutMs ?? 15_000
        let start = ContinuousClock.now
        let reply = try await cliCall("Runtime.evaluate", [
            "expression": expression, "returnByValue": true, "awaitPromise": awaitPromise, "userGesture": true,
            "timeout": budget,
        ], timeout: .milliseconds(budget + 200)) {
            start.duration(to: .now) >= .milliseconds(budget - 10) ? .executionTimeout : .javascriptException($0)
        }
        return Self.cliScriptResult(reply)
    }

    public func cliReadPageText(maxChars: Int) async throws -> BrowserCLIPageText {
        let limit = max(0, maxChars)
        try await cliRequireWebDocument()
        let generation = documentGeneration
        // The reader consults `isCurrent` before and after each of its DevTools calls.
        let isCurrent: @MainActor () -> Bool = { [weak self] in (try? self?.cliRequireDocument()) != nil }
        var text = (try? await readAIPage(revision: generation, isCurrent: isCurrent)) ?? ""
        try Task.checkCancellation()
        try await cliRequireWebDocument()
        // The reader keeps visible prose only and stops at 24,000 characters; a page with no
        // such prose, or a caller that wants more, gets the document's rendered text.
        if text.isEmpty || (text.count >= 24000 && limit > text.count) {
            let reply = try await cliCall("Runtime.evaluate", [
                "expression": "document.body ? document.body.innerText : ''", "returnByValue": true,
            ]) { BrowserCLIControlError.unavailable($0) }
            if let value = (reply["result"] as? [String: Any])?["value"] as? String { text = value }
        }
        guard generation == documentGeneration else { throw BrowserEngineError.documentChanged }
        let state = navigationState
        return BrowserCLIPageText(title: state.title ?? "", url: (state.committedURL ?? state.url)?.absoluteString ?? "",
                                  text: String(text.prefix(limit)))
    }

    public func cliPositionPointer(x: Double, y: Double) async throws {
        _ = try await cliCall("Input.dispatchMouseEvent", ["type": "mouseMoved", "x": x, "y": y]) {
            BrowserCLIControlError.inputFailed($0)
        }
    }

    public func cliDispatchClick(x: Double, y: Double) async throws {
        guard x.isFinite, y.isFinite else { throw BrowserCLIControlError.inputFailed("Click coordinates must be finite") }
        for (type, extra) in [("mousePressed", ["button": "left", "clickCount": 1] as [String: Any]),
                              ("mouseReleased", ["button": "left", "clickCount": 1] as [String: Any])] {
            var params: [String: Any] = ["type": type, "x": x, "y": y]
            params.merge(extra) { $1 }
            _ = try await cliCall("Input.dispatchMouseEvent", params) { BrowserCLIControlError.inputFailed($0) }
        }
    }

    public func cliInsertText(_ text: String) async throws {
        _ = try await cliCall("Input.insertText", ["text": text]) { BrowserCLIControlError.inputFailed($0) }
    }

    public func cliDispatchKeyPress(_ event: BrowserCLIKeyEvent) async throws {
        guard let key = BrowserCLIKeyDescriptor(event) else {
            throw BrowserCLIControlError.inputFailed("Unknown key \(event.key) \(event.modifiers.joined(separator: "+"))")
        }
        var down: [String: Any] = [
            "type": key.text.isEmpty ? "rawKeyDown" : "keyDown", "key": key.key, "code": key.code,
            "windowsVirtualKeyCode": key.windowsVirtualKeyCode, "nativeVirtualKeyCode": key.nativeVirtualKeyCode,
            "modifiers": key.modifiers,
        ]
        if let command = key.editingCommand { down["commands"] = [command] }
        if !key.text.isEmpty {
            down["text"] = key.text
            down["unmodifiedText"] = key.text
        }
        _ = try await cliCall("Input.dispatchKeyEvent", down) { BrowserCLIControlError.inputFailed($0) }
        let up: [String: Any] = [
            "type": "keyUp", "key": key.key, "code": key.code, "windowsVirtualKeyCode": key.windowsVirtualKeyCode,
            "nativeVirtualKeyCode": key.nativeVirtualKeyCode, "modifiers": key.modifiers,
        ]
        _ = try await cliCall("Input.dispatchKeyEvent", up) { BrowserCLIControlError.inputFailed($0) }
    }

    public func cliCapturePDF() async throws -> Data {
        try await cliRequireWebDocument()
        let generation = documentGeneration
        // CEF requires a path. Never let a peer choose where the browser writes.
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("page.pdf")
        let printed = await withCheckedContinuation { (reply: CheckedContinuation<Bool, Never>) in
            let box = Unmanaged.passRetained(CLIPrintReply(reply))
            if ACRPrintPDF(token, file.path, { context, ok in
                guard let context else { return }
                Unmanaged<CLIPrintReply>.fromOpaque(context).takeRetainedValue().reply.resume(returning: ok != 0)
            }, box.toOpaque()) == 0 {
                box.release()
                reply.resume(returning: false)
            }
        }
        try Task.checkCancellation()
        try await cliRequireWebDocument()
        guard generation == documentGeneration else { throw BrowserEngineError.documentChanged }
        guard printed, let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 25_165_824,
              let data = try? Data(contentsOf: file), data.starts(with: "%PDF-".utf8) else {
            throw BrowserCLIControlError.unavailable("PDF export failed or exceeded the response limit")
        }
        return data
    }

    public func cliCapturePNGScreenshot(fullPage: Bool, width: Int?) async throws -> Data {
        setPageFrozen(false)
        try await cliRequireWebDocument()
        let request = BrowserSnapshotRequest(width: try BrowserCLIPNG.width(width), fullPage: fullPage)
        let snapshot: BrowserSurfaceSnapshot
        do {
            snapshot = try await captureSnapshot(request)
        } catch let error as BrowserEngineError {
            if fullPage, case .snapshotUnavailable = error {
                throw BrowserCLIControlError.screenshotFailed(
                    "Full-page capture failed. Limit: 100,000 CSS pixels per side and 100 million CSS pixels total. Try a viewport capture.")
            }
            throw BrowserCLIControlError.screenshotFailed("Screenshot failed: \(error)")
        }
        try Task.checkCancellation()
        try await cliRequireWebDocument()
        return try BrowserCLIPNG.encode(snapshot.image)
    }

    private static let cliForeignContent = BrowserCLIControlError.unavailable("This tab shows content the CLI cannot control")

    private func cliRequireDocument() throws {
        guard !isDisposed else { throw BrowserEngineError.surfaceDisposed }
        guard webContent == nil else { throw Self.cliForeignContent }
        guard isBrowserCreated else { throw BrowserCLIControlError.unavailable("The page is not ready yet") }
        try cliRequireControllableDocument()
        guard pendingDialogRequests.isEmpty else { throw BrowserCLIControlError.dialogOpen }
    }

    /// The surface's own state is not enough: after a failed load it reports the http address while
    /// the tab shows Chromium's internal error page. The page's main frame tells them apart.
    func cliRequireWebDocument() async throws {
        try cliRequireDocument()
        let (ok, reply) = await devToolsCall("Page.getFrameTree", wakesPage: true)
        try Task.checkCancellation()
        try cliRequireDocument()
        guard ok, let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any] else {
            throw BrowserCLIControlError.unavailable("The page did not answer")
        }
        guard Self.cliFrameTreeShowsWebDocument(object) else { throw BrowserCLIControlError.restrictedPage }
    }

    /// False for Chromium's error pages (`unreachableUrl`, `chrome-error:`) and for any main frame
    /// outside the allowlist.
    nonisolated static func cliFrameTreeShowsWebDocument(_ reply: [String: Any]) -> Bool {
        guard let tree = reply["frameTree"] as? [String: Any], let frame = tree["frame"] as? [String: Any] else { return false }
        return BrowserCLIControlPolicy.allowsMainFrame(url: frame["url"] as? String, unreachableURL: frame["unreachableUrl"] as? String)
    }

    /// The only way this extension sends a DevTools command that reads or changes the page.
    func cliCall(
        _ method: String, _ params: [String: Any], timeout: Duration = .seconds(8),
        failure: (String) -> BrowserCLIControlError
    ) async throws -> [String: Any] {
        try await cliRequireWebDocument()
        let body = try JSONSerialization.data(withJSONObject: params)
        let (ok, reply) = await devToolsCall(method, params: String(decoding: body, as: UTF8.self), timeout: timeout, wakesPage: true)
        try Task.checkCancellation()
        // The result, or the failure, of a document that became restricted meanwhile is discarded.
        try cliRequireDocument()
        guard ok else { throw failure("\(method) failed or timed out") }
        return (try? JSONSerialization.jsonObject(with: reply) as? [String: Any]) ?? [:]
    }

    /// Converts a `Runtime.evaluate` reply into a script result.
    nonisolated static func cliScriptResult(_ reply: [String: Any]) -> BrowserCLIScriptResult {
        if let details = reply["exceptionDetails"] as? [String: Any] {
            let exception = details["exception"] as? [String: Any]
            let message = (exception?["description"] as? String)
                ?? (exception?["value"]).flatMap { $0 as? String }
                ?? (details["text"] as? String) ?? "Uncaught exception"
            return BrowserCLIScriptResult(valueJSON: "null", exceptionMessage: message)
        }
        guard let result = reply["result"] as? [String: Any] else { return BrowserCLIScriptResult(valueJSON: "null") }
        if let unserializable = result["unserializableValue"] as? String {
            // NaN, Infinity, -0 and BigInt values have no JSON form; keep their spelling as text.
            return BrowserCLIScriptResult(valueJSON: Self.cliJSON(unserializable))
        }
        guard let value = result["value"] else { return BrowserCLIScriptResult(valueJSON: "null") }
        return BrowserCLIScriptResult(valueJSON: Self.cliJSON(value))
    }

    nonisolated static func cliJSON(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) else {
            return "null"
        }
        return String(decoding: data, as: UTF8.self)
    }
}

private final class CLIPrintReply: Sendable {
    let reply: CheckedContinuation<Bool, Never>
    init(_ reply: CheckedContinuation<Bool, Never>) { self.reply = reply }
}
