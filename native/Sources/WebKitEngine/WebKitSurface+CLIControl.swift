import Foundation
import WebKit
import BrowserEngine

/// User-enabled CLI control through page scripts. WebKit exposes no trusted input injection, so
/// clicks and keys are synthetic DOM events: pages that check `isTrusted` ignore them.
extension WebKitSurface: BrowserCLIControlSurface {
    public func cliEvaluateJavaScript(_ expression: String, awaitPromise: Bool) async throws -> BrowserCLIScriptResult {
        let body = """
        try {
          let value = (0, eval)(expression);
          if (awaitPromise) value = await value;
          const json = value === undefined ? undefined : JSON.stringify(value);
          return { value: json === undefined ? 'null' : json };
        } catch (error) {
          return { exception: String(error && error.stack ? error.stack : error) };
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

    public func cliCapturePNGScreenshot(fullPage: Bool, width: Int?) async throws -> Data {
        guard !fullPage else { throw BrowserCLIControlError.unavailable("Full-page screenshots need the Chromium engine") }
        let snapshot: BrowserSurfaceSnapshot
        do {
            snapshot = try await captureSnapshot(BrowserSnapshotRequest(width: try BrowserCLIPNG.width(width)))
        } catch let error as BrowserEngineError {
            throw BrowserCLIControlError.screenshotFailed("Screenshot failed: \(error)")
        }
        return try BrowserCLIPNG.encode(snapshot.image)
    }

    private func cliCall(
        _ body: String, _ arguments: [String: Any], failure: (String) -> BrowserCLIControlError
    ) async throws -> Any? {
        guard !isDisposed else { throw BrowserEngineError.surfaceDisposed }
        do {
            let value = try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
            guard !isDisposed else { throw BrowserEngineError.surfaceDisposed }
            return value
        } catch let error as BrowserEngineError {
            throw error
        } catch {
            let info = (error as NSError).userInfo
            throw failure(info["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)
        }
    }
}
