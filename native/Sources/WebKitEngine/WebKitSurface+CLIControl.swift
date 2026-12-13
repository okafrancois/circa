import Foundation
import WebKit
import BrowserEngine

/// User-enabled CLI control through page scripts. WebKit exposes no trusted input injection, so
/// clicks and keys are synthetic DOM events: pages that check `isTrusted` ignore them.
extension WebKitSurface: BrowserCLIControlSurface {
    /// WebKit pages are never discarded in place: a suspended tab has no surface at all.
    public func cliWakePage() throws -> Bool { false }

    public func cliHistoryDestination(forward: Bool) -> URL? {
        let list = webView.backForwardList
        return (forward ? list.forwardItem : list.backItem)?.url
    }

    public func cliEvaluateJavaScript(_ expression: String, awaitPromise: Bool) async throws -> BrowserCLIScriptResult {
        let body = """
        try {
          let value = (0, eval)(expression);
          if (awaitPromise) value = await value;
          const json = value === undefined ? undefined : JSON.stringify(value);
          return { value: json === undefined ? 'null' : json };
        } catch (error) {
          const text = String(error), stack = error && error.stack ? String(error.stack) : '';
          return { exception: stack.includes(text) ? stack : [text, stack].filter(Boolean).join('\\n') };
        }
        """
        let reply = try await cliCall(body, ["expression": expression, "awaitPromise": awaitPromise]) {
            BrowserCLIControlError.javascriptException($0)
        }
        let object = reply as? [String: Any]
        if let exception = object?["exception"] as? String {
            return BrowserCLIScriptResult(valueJSON: "null", exceptionMessage: exception)
        }
        return BrowserCLIScriptResult(valueJSON: object?["value"] as? String ?? "null")
    }

    public func cliReadPageText(maxChars: Int) async throws -> BrowserCLIPageText {
        let limit = max(0, maxChars)
        let body = """
        const text = document.body ? document.body.innerText : '';
        return { title: document.title, url: location.href, text: text.slice(0, limit) };
        """
        let object = try await cliCall(body, ["limit": limit]) { BrowserCLIControlError.unavailable($0) } as? [String: Any]
        return BrowserCLIPageText(
            title: object?["title"] as? String ?? webView.title ?? "",
            url: object?["url"] as? String ?? webView.url?.absoluteString ?? "",
            text: String((object?["text"] as? String ?? "").prefix(limit)))
    }

    public func cliPositionPointer(x: Double, y: Double) async throws {
        let body = """
        const el = document.elementFromPoint(x, y);
        if (!el) return false;
        const base = { bubbles: true, composed: true, clientX: x, clientY: y, view: window };
        el.dispatchEvent(new PointerEvent('pointermove', { ...base, pointerId: 1, pointerType: 'mouse' }));
        el.dispatchEvent(new MouseEvent('mouseover', base));
        el.dispatchEvent(new MouseEvent('mousemove', base));
        return true;
        """
        let hit = try await cliCall(body, ["x": x, "y": y]) { BrowserCLIControlError.inputFailed($0) } as? Bool
        guard hit == true else { throw BrowserCLIControlError.inputFailed("No element under the pointer.") }
    }

    public func cliDispatchClick(x: Double, y: Double) async throws {
        guard x.isFinite, y.isFinite else { throw BrowserCLIControlError.inputFailed("Click coordinates must be finite") }
        let body = """
        const target = document.elementFromPoint(x, y);
        if (!target) return false;
        const base = { bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y, view: window, button: 0 };
        target.dispatchEvent(new PointerEvent('pointermove', { ...base, pointerId: 1, pointerType: 'mouse' }));
        target.dispatchEvent(new MouseEvent('mousemove', base));
        target.dispatchEvent(new PointerEvent('pointerdown', { ...base, pointerId: 1, pointerType: 'mouse', buttons: 1 }));
        target.dispatchEvent(new MouseEvent('mousedown', { ...base, buttons: 1, detail: 1 }));
        if (typeof target.focus === 'function') target.focus();
        target.dispatchEvent(new PointerEvent('pointerup', { ...base, pointerId: 1, pointerType: 'mouse' }));
        target.dispatchEvent(new MouseEvent('mouseup', { ...base, detail: 1 }));
        if (typeof target.click === 'function') target.click();
        return true;
        """
        let hit = try await cliCall(body, ["x": x, "y": y]) { BrowserCLIControlError.inputFailed($0) } as? Bool
        guard hit == true else { throw BrowserCLIControlError.inputFailed("No element at \(x), \(y)") }
    }

    public func cliInsertText(_ text: String) async throws {
        let body = """
        const target = document.activeElement || document.body;
        if (document.execCommand && document.execCommand('insertText', false, text)) return true;
        if (target && 'value' in target) {
          const start = target.selectionStart ?? target.value.length, end = target.selectionEnd ?? start;
          target.value = target.value.slice(0, start) + text + target.value.slice(end);
          if (target.setSelectionRange) target.setSelectionRange(start + text.length, start + text.length);
          target.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: text }));
          return true;
        }
        return false;
        """
        let inserted = try await cliCall(body, ["text": text]) { BrowserCLIControlError.inputFailed($0) } as? Bool
        guard inserted == true else { throw BrowserCLIControlError.inputFailed("No focused editable element") }
    }

    public func cliDispatchKeyPress(_ event: BrowserCLIKeyEvent) async throws {
        guard let key = BrowserCLIKeyDescriptor(event) else {
            throw BrowserCLIControlError.inputFailed("Unknown key \(event.key) \(event.modifiers.joined(separator: "+"))")
        }
        let body = """
        const target = document.activeElement || document.body;
        const init = { key, code, keyCode, which: keyCode, bubbles: true, cancelable: true, composed: true,
                       altKey: alt, ctrlKey: ctrl, metaKey: meta, shiftKey: shift };
        const proceed = target.dispatchEvent(new KeyboardEvent('keydown', init));
        if (proceed && text && text !== '\\r') {
          target.dispatchEvent(new KeyboardEvent('keypress', { ...init, charCode: text.charCodeAt(0) }));
          if (document.execCommand) document.execCommand('insertText', false, text);
        }
        target.dispatchEvent(new KeyboardEvent('keyup', init));
        return true;
        """
        _ = try await cliCall(body, [
            "key": key.key, "code": key.code, "keyCode": key.windowsVirtualKeyCode, "text": key.text,
            "alt": key.alt, "ctrl": key.ctrl, "meta": key.meta, "shift": key.shift,
        ]) { BrowserCLIControlError.inputFailed($0) }
    }

    public func cliCapturePDF() async throws -> Data {
        try cliRequireControllableDocument()
        let data = try await webView.pdf()
        try cliRequireControllableDocument()
        return data
    }

    public func cliCapturePNGScreenshot(fullPage: Bool, width: Int?) async throws -> Data {
        guard !fullPage else { throw BrowserCLIControlError.unavailable("Full-page screenshots need the Chromium engine") }
        try cliRequireControllableDocument()
        let snapshot: BrowserSurfaceSnapshot
        do {
            snapshot = try await captureSnapshot(BrowserSnapshotRequest(width: try BrowserCLIPNG.width(width)))
        } catch let error as BrowserEngineError {
            throw BrowserCLIControlError.screenshotFailed("Screenshot failed: \(error)")
        }
        try Task.checkCancellation()
        try cliRequireControllableDocument()
        return try BrowserCLIPNG.encode(snapshot.image)
    }

    /// The only way this extension runs a script in the page.
    private func cliCall(
        _ body: String, _ arguments: [String: Any], failure: (String) -> BrowserCLIControlError
    ) async throws -> Any? {
        try Task.checkCancellation()
        guard !isDisposed else { throw BrowserEngineError.surfaceDisposed }
        try cliRequireControllableDocument()
        do {
            let value = try await cliRun(body, arguments)
            try Task.checkCancellation()
            guard !isDisposed else { throw BrowserEngineError.surfaceDisposed }
            try cliRequireControllableDocument()
            return value
        } catch let error as BrowserEngineError {
            throw error
        } catch let error as BrowserCLIControlError {
            try cliRequireControllableDocument()
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            // The failure text comes from the page: it is withheld too once the page is restricted.
            try cliRequireControllableDocument()
            if let thrown = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String {
                throw BrowserCLIControlError.javascriptException(thrown)
            }
            throw failure(error.localizedDescription)
        }
    }

    /// WebKit may never answer a script whose page left in the meantime, and cannot interrupt one:
    /// waiting ends with the answer, the caller's cancellation or the time limit.
    private func cliRun(_ body: String, _ arguments: [String: Any], timeout: Duration = .seconds(8)) async throws -> Any? {
        let pending = CLIPendingScript()
        let limit = Task { @MainActor in
            do { try await Task.sleep(for: timeout) } catch { return }
            pending.finish(.failure(BrowserCLIControlError.unavailable("The page did not answer")))
        }
        defer { limit.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending.continuation = continuation
                if Task.isCancelled { return pending.finish(.failure(CancellationError())) }
                webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
                    pending.finish(result.map { CLIScriptReply(value: $0) })
                }
            }.value
        } onCancel: {
            Task { @MainActor in pending.finish(.failure(CancellationError())) }
        }
    }
}

/// What a script returned: property-list values handed over once, on the main actor.
private struct CLIScriptReply: @unchecked Sendable {
    let value: Any?
}

/// One script call waiting for its first outcome.
@MainActor
private final class CLIPendingScript {
    var continuation: CheckedContinuation<CLIScriptReply, any Error>?

    func finish(_ result: Result<CLIScriptReply, any Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}
