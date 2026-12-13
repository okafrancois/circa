import AppKit
import BrowserEngine
import ChromiumEngine
import Foundation

/// File System Access pickers on a real hosted Chromium tab (`--orbit-smoke-file-system-access`).
/// The responder answers as the native panel would for each requested mode: a file panel cannot
/// return a folder. Chrome's own access dialog is accepted through its in-process accessibility
/// tree. Synthetic files only, in a private temporary folder. Requires engine r30 for the directory picker.
extension OrbitSmokeDriver {
    func fileSystemAccess(_ window: OrbitWindowController, _ engine: ChromiumBrowserEngine) async {
        let url = URL(string: "/essentials/fsa", relativeTo: fixture)!.absoluteURL
        window.openTab(url: url)
        guard let tab = await committed(window, url) else {
            record("fsa.page", "failed", ["reason": "the fixture did not commit"]); return
        }
        func evaluate(_ script: String) async -> String? {
            try? await engine.conformanceProbe?.evaluateScript(script, in: tab)
        }
        func settled(_ name: String, _ seconds: Double = 8) async -> String {
            let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
            while ContinuousClock.now < deadline, !finished {
                if let value = await evaluate("String(window.\(name))"), value != "pending" { return value }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return await evaluate("String(window.\(name))") ?? "none"
        }
        // The commit callback precedes renderer completion and the first synthetic gesture's
        // browser-side activation notification. Prepare the document in a separate probe turn.
        guard await until(8, { !tab.navigationState.isLoading }),
              await evaluate("document.readyState") == "complete" else {
            record("fsa.page", "failed", ["reason": "the fixture did not finish loading"]); return
        }
        let activationBefore = await evaluate("String(navigator.userActivation.isActive)") ?? "none"

        func windowClasses() -> [String] {
            NSApp.windows.map { String(describing: type(of: $0)) }.sorted()
        }
        /// Engine-owned windows (Chrome Views dialogs) that are not part of the Orbit shell.
        func engineWindows() -> [[String: Any]] {
            NSApp.windows.filter { String(describing: type(of: $0)) == "NativeWidgetMacNSWindow" }.map {
                ["visible": $0.isVisible, "sheet": $0.isSheet, "parent": $0.sheetParent.map { String(describing: type(of: $0)) }
                    ?? $0.parent.map { String(describing: type(of: $0)) } ?? "none",
                 "onScreen": $0.occlusionState.contains(.visible), "level": $0.level.rawValue,
                 "width": Int($0.frame.width), "height": Int($0.frame.height), "title": $0.title.isEmpty ? "empty" : "set"]
            }
        }
        /// Buttons of the engine's permission dialog, through its in-process accessibility tree
        /// (no synthetic system input). A hidden run never orders the dialog on screen.
        func engineDialogButtons() -> [NSObject] {
            var buttons: [NSObject] = []
            func value(_ element: NSObject, _ key: String) -> Any? {
                element.responds(to: NSSelectorFromString(key)) ? element.value(forKey: key) : nil
            }
            func walk(_ element: Any, _ depth: Int) {
                guard depth < 16, let element = element as? NSObject else { return }
                if (value(element, "accessibilityRole") as? String) == NSAccessibility.Role.button.rawValue { buttons.append(element) }
                for child in value(element, "accessibilityChildren") as? [Any] ?? [] { walk(child, depth + 1) }
            }
            for window in NSApp.windows where String(describing: type(of: window)) == "NativeWidgetMacNSWindow" {
                walk(window, 0)
            }
            return buttons
        }
        func title(_ element: NSObject) -> String {
            for key in ["accessibilityTitle", "accessibilityLabel", "accessibilityValue", "accessibilityIdentifier"]
            where element.responds(to: NSSelectorFromString(key)) {
                if let text = element.value(forKey: key) as? String, !text.isEmpty { return text }
            }
            return "untitled:" + String(describing: type(of: element))
        }
        /// Answers the engine's access dialog as the user would: its accept or its refusal button.
        func answerEngineDialog(_ result: String, accept: Bool = true) async -> [String] {
            try? await Task.sleep(for: .seconds(1))
            let before = await evaluate("String(window.\(result))") ?? "none"
            func refuses(_ text: String) -> Bool {
                let lower = text.lowercased().replacingOccurrences(of: "’", with: "'")
                return ["cancel", "don't", "block", "deny"].contains { lower.contains($0) }
            }
            let shown = await until(5) { () -> [NSObject]? in
                let buttons = engineDialogButtons()
                return buttons.isEmpty ? nil : buttons
            } ?? []
            let wanted = shown.first { !title($0).hasPrefix("untitled") && refuses(title($0)) != accept }
            var pressed = "none"
            if let button = wanted {
                pressed = title(button)
                let press = NSSelectorFromString("accessibilityPerformPress")
                if button.responds(to: press), let implementation = button.method(for: press) {
                    typealias Press = @convention(c) (AnyObject, Selector) -> Bool
                    _ = unsafeBitCast(implementation, to: Press.self)(button, press)
                }
            }
            return ["pageBefore=" + before, "pressed=" + pressed] + shown.map(title)
        }

        // Chromium refuses every path below a hidden folder of the home directory, where a worktree
        // and its run root may live. The files stay in a private temporary folder, removed at the end.
        let reports = FileManager.default.temporaryDirectory
            .appendingPathComponent("circa-fsa-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: reports) }
        let folder = reports.appendingPathComponent("fsa-folder", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data("one".utf8).write(to: folder.appendingPathComponent("one.txt"))
        try? Data("two".utf8).write(to: folder.appendingPathComponent("two.txt"))
        let existing = reports.appendingPathComponent("fsa-existing.txt")
        try? Data("before".utf8).write(to: existing)
        let saved = reports.appendingPathComponent("fsa-saved.txt")
        let other = reports.appendingPathComponent("fsa-other", isDirectory: true)
        try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        var chosenFolder = folder

        var requests: [BrowserFileChooserRequest] = []
        BrowserFileChooserPresenter.shared.responder = { request in
            requests.append(request)
            switch request.mode {
            case .save: return [saved]
            case .openFolder, .openExistingFolder: return [chosenFolder]
            case .open, .openMultiple: return [existing]
            }
        }
        defer { BrowserFileChooserPresenter.shared.responder = nil }
        let windowsBefore = windowClasses()

        // 1. showSaveFilePicker: the chosen path is created and written, with no other window.
        _ = await evaluate("""
            window.__save = 'pending'; showSaveFilePicker({suggestedName: 'fsa-saved.txt'}).then(async h => {
              const w = await h.createWritable(); await w.write('orbit-fsa-saved'); await w.close();
              window.__save = 'ok|' + h.name }).catch(e => window.__save = 'error|' + e.name + '|' + e.message); 1
            """)
        let save = await settled("__save")
        let savedText = (try? String(contentsOf: saved, encoding: .utf8)) ?? "missing"
        check("fsa.save-picker", requests.last?.mode == .save && save == "ok|fsa-saved.txt" && savedText == "orbit-fsa-saved",
              ["mode": requests.last.map { "\($0.mode)" } ?? "none", "page": save, "file": savedText,
               "activationBefore": activationBefore, "windows": windowClasses()])

        // 2. Opening and saving are distinct user gestures. The picker consumes its activation;
        // request write access in a separate probe turn, as a subsequent Save action would.
        let openBefore = requests.count
        _ = await evaluate("""
            window.__open = 'pending'; showOpenFilePicker().then(([h]) => {
              window.__fsaOpenedHandle = h; window.__opened = h.name; window.__open = 'ok|' + h.name
            }).catch(e => window.__open = 'error|' + e.name + '|' + e.message); 1
            """)
        let open = await settled("__open")
        _ = await evaluate("""
            window.__write = 'pending'; (async () => {
              const h = window.__fsaOpenedHandle; const w = await h.createWritable();
              await w.write('orbit-fsa-written'); await w.close(); window.__write = 'ok|' + h.name
            })().catch(e => window.__write = 'error|' + e.name + '|' + e.message); 1
            """)
        let writeAsk = await answerEngineDialog("__write")
        let write = await settled("__write")
        let opened = await evaluate("String(window.__opened)") ?? "none"
        let existingText = (try? String(contentsOf: existing, encoding: .utf8)) ?? "missing"
        check("fsa.open-write", open == "ok|fsa-existing.txt" && write == "ok|fsa-existing.txt" && existingText == "orbit-fsa-written",
              ["mode": requests.dropFirst(openBefore).first.map { "\($0.mode)" } ?? "none", "opened": opened,
                "openPage": open, "page": write, "file": existingText, "dialogButtons": writeAsk, "engineWindows": engineWindows()])

        // 3. showDirectoryPicker: Orbit must offer a folder panel, and the page then lists the folder.
        let directoryBefore = requests.count
        _ = await evaluate("""
            window.__dir = 'pending'; showDirectoryPicker().then(async h => {
              const names = []; for await (const [name] of h.entries()) names.push(name);
              window.__dir = h.kind + '|' + h.name + '|' + names.sort().join(',') }).catch(e => window.__dir = 'error|' + e.name + '|' + e.message); 1
            """)
        let directoryAsk = await answerEngineDialog("__dir")
        let directory = await settled("__dir")
        let directoryRequest = requests.dropFirst(directoryBefore).first
        check("fsa.directory-picker-mode", directoryRequest?.mode == .openExistingFolder,
              ["mode": directoryRequest.map { "\($0.mode)" } ?? "none", "page": directory, "windows": windowClasses()])
        check("fsa.directory-picker-page", directory == "directory|fsa-folder|one.txt,two.txt",
              ["page": directory, "dialogButtons": directoryAsk])

        // 4. A refused access dialog gives the page no handle (another folder: access to the first stays granted).
        chosenFolder = other
        _ = await evaluate("""
            window.__refused = 'pending'; showDirectoryPicker().then(h => window.__refused = 'handle|' + h.name,
              e => window.__refused = 'error|' + e.name); 1
            """)
        let refusalAsk = await answerEngineDialog("__refused", accept: false)
        let refused = await settled("__refused")
        check("fsa.directory-picker-refused", refused == "error|AbortError",
              ["page": refused, "dialogButtons": refusalAsk])
        record("fsa.windows", "observed", ["before": windowsBefore, "after": windowClasses()])
        _ = window.session.closeOwnedSurface(tab)
    }
}
