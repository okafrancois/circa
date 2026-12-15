import AppKit
import BrowserCore
import BrowserEngine
import ChromiumEngine
import QuartzCore
import ObjectiveC.runtime

/// Opt-in native file-opening checks. Every fixture and output stays in the synthetic root.
@MainActor
enum OrbitLocalFilesProbe {
    private static var sourceBoard: NSPasteboard?
    private static var sourceClass: AnyClass?

    // Keep the real renderer drag inside this test process instead of starting an OS drag.
    private static func captureDrag(from target: NSView, into board: NSPasteboard) -> Bool {
        let type: AnyClass = object_getClass(target)!
        if sourceClass == nil {
            let selector = #selector(NSView.beginDraggingSession(with:event:source:))
            guard let method = class_getInstanceMethod(type, selector) else { return false }
            let block: @convention(block) (NSView, NSArray, NSEvent, AnyObject) -> AnyObject? = { _, items, _, _ in
                MainActor.assumeIsolated {
                    if let first = items.firstObject as? NSDraggingItem, let writer = first.item as? NSPasteboardWriting {
                        sourceBoard?.writeObjects([writer])
                    }
                }
                return nil
            }
            guard class_addMethod(type, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method)) else { return false }
            sourceClass = type
        }
        sourceBoard = board
        return type === sourceClass
    }

    static func run(_ app: OrbitApplication, owner: OrbitWindowController, root: URL,
                    command: [String: String]) async -> [String: Any] {
        guard ["lab.orbit.orbit.image-drop", "lab.orbit.orbit.local-files-pdf", "lab.orbit.orbit.local-files-restore"].contains(Bundle.main.bundleIdentifier ?? ""),
              let confinement = activeSyntheticDataGuard(), (try? confinement.checkInside(root)) != nil,
              let window = owner.window,
              NSRunningApplication.current.processIdentifier == getpid(), window.windowController === owner else { return ["refused": true] }
        let appearance = command["appearance"] ?? "light"
        NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        let file = root.appendingPathComponent("synthetic.pdf")
        let captures = root.appendingPathComponent("captures")
        try? FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        let operation = command["operation"] ?? "status"
        if operation == "web-drop", Bundle.main.bundleIdentifier == "lab.orbit.orbit.image-drop",
           let port = command["port"].flatMap(UInt16.init),
           let page = URL(string: "http://127.0.0.1:\(port)/"),
           let kind = command["target"], ["input", "zone", "editor", "rich", "cancel", "multiple", "background"].contains(kind) {
            let url = page.appendingPathComponent(kind)
            owner.submitAddress(url.absoluteString)
            await owner.session.waitForPendingCommands()
            guard let surface = owner.session.selectedSurface else { return ["missingSurface": true] }
            for _ in 0..<100 {
                if surface.navigationState.committedURL == url, !surface.navigationState.isLoading,
                   await OrbitPerformanceProbe.evaluate(surface, "({ready:!!window.report && source.naturalWidth === 1})")?["ready"] as? Bool == true { break }
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard surface.navigationState.committedURL == url else { return ["missingPage": true] }
            let generation = surface.documentGeneration
            let count = owner.session.snapshot?.tabs.count
            let host = surface.hostView
            let location = host.convert(NSPoint(x: host.bounds.midX, y: host.bounds.midY), to: nil)
            var hit = window.contentView?.hitTest(location)
            while let current = hit, current.registeredDraggedTypes.isEmpty { hit = current.superview }
            guard let target = hit, target.responds(to: NSSelectorFromString("draggingSession:endedAtPoint:operation:")) else { return ["missingDestination": true] }
            func ownsTarget() -> Bool {
                guard target.window === window, target.isDescendant(of: host), owner.session.selectedSurface === surface,
                      let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber)) as? [[String: Any]]
                else { return false }
                return rows.contains { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid()
                    && ($0[kCGWindowNumber as String] as? Int) == window.windowNumber }
            }
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            let image = root.appendingPathComponent("source.png")
            if command["source"] == "web" {
                guard ownsTarget(), captureDrag(from: target, into: pasteboard) else { return ["refused": true] }
                defer { sourceBoard = nil }
                for (type, offset) in [(NSEvent.EventType.leftMouseDown, 35.0), (.leftMouseDragged, 60.0), (.leftMouseDragged, 85.0)] {
                    let point = host.convert(NSPoint(x: offset, y: host.isFlipped ? offset : host.bounds.height - offset), to: nil)
                    guard ownsTarget(), let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { return ["refused": true] }
                    window.sendEvent(event)
                    try? await Task.sleep(for: .milliseconds(50))
                }
                for _ in 0..<20 {
                    if pasteboard.types?.contains(.png) == true { break }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard pasteboard.types?.contains(.png) == true else { return ["missingImage": true] }
            } else if kind == "multiple" {
                pasteboard.writeObjects([image as NSURL, root.appendingPathComponent("second.png") as NSURL])
            } else {
                pasteboard.writeObjects([image as NSURL])
            }
            let drop = LocalFileDraggingInfo(window: window, pasteboard: pasteboard, location: location)
            guard ownsTarget() else { return ["refused": true] }
            let entered = target.draggingEntered(drop)
            let hover = owner.navigationActionPolicy(for: .init(url: image, isMainFrame: true, kind: .typed), in: surface)
            var updated: NSDragOperation = []
            for _ in 0..<5 {
                try? await Task.sleep(for: .milliseconds(60))
                guard ownsTarget() else { return ["refused": true] }
                updated = target.draggingUpdated(drop)
            }
            guard ownsTarget() else { return ["refused": true] }
            let accepted = !updated.isEmpty && target.prepareForDragOperation(drop) && target.performDragOperation(drop)
            if accepted { target.concludeDragOperation(drop) } else { target.draggingExited(drop) }
            if command["source"] == "web", ownsTarget() {
                let selector = NSSelectorFromString("draggingSession:endedAtPoint:operation:")
                typealias End = @convention(c) (NSView, Selector, AnyObject?, NSPoint, UInt) -> Void
                let end = unsafeBitCast(target.method(for: selector), to: End.self)
                end(target, selector, nil, window.convertPoint(toScreen: location), updated.rawValue)
            }
            try? await Task.sleep(for: .milliseconds(500))
            await owner.session.waitForPendingCommands()
            let report = await OrbitPerformanceProbe.evaluate(surface, "window.readReport?.()") ?? [:]
            return ["nativeDestination": NSStringFromClass(type(of: target)), "accepted": accepted,
                    "entered": entered.rawValue, "updated": updated.rawValue, "report": report,
                    "samePage": surface.documentGeneration == generation && surface.navigationState.committedURL == url,
                    "sameTab": owner.session.selectedSurface === surface && owner.session.snapshot?.tabs.count == count,
                    "fileOpened": surface.navigationState.committedURL?.resolvingSymlinksInPath() == image.resolvingSymlinksInPath(),
                    "ungrantedOnHover": hover == .cancel,
                    "ungranted": owner.navigationActionPolicy(for: .init(url: image, isMainFrame: true, kind: .typed), in: surface) == .cancel]
        }
        if operation == "panel" || operation == "panel-choose" {
            NSApp.activate(ignoringOtherApps: true)
            owner.window?.makeKey()

            _ = app.commands.registry.dispatch(.openFile, origin: .menu)
        } else if operation == "typed" {
            owner.submitAddress(file.path)
            await owner.session.waitForPendingCommands()
        } else if operation == "sidebar" {
            let list = owner.sidebar.page.list
            let point = owner.sidebar.convert(NSPoint(x: 50, y: list.bounds.maxY - 20), from: list)
            _ = owner.sidebar.updateFileDrop([file], at: point)
            try? await Task.sleep(for: .milliseconds(400))
            captureView(window.contentView, to: captures.appendingPathComponent("sidebar-drop-" + appearance + ".png"))
            _ = owner.sidebar.commitFileDrop([file], at: point)
            await owner.session.waitForPendingCommands()
        }
        if operation == "panel-choose", let panel = window.attachedSheet as? NSOpenPanel {
            panel.directoryURL = root
            panel.nameFieldStringValue = file.lastPathComponent
        }
        if operation == "visible" {
            window.setFrame(NSRect(x: 40, y: 40, width: 1020, height: 720), display: true)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        if operation == "content", let surface = owner.session.selectedSurface {
            let host = surface.hostView
            let location = host.convert(NSPoint(x: host.bounds.midX, y: host.bounds.midY), to: nil)
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            let dropped = root.appendingPathComponent("synthetic-drop.pdf")
            if !FileManager.default.fileExists(atPath: dropped.path) { try? FileManager.default.copyItem(at: file, to: dropped) }
            pasteboard.writeObjects([dropped as NSURL])
            let drop = LocalFileDraggingInfo(window: window, pasteboard: pasteboard, location: location)
            var target = window.contentView?.hitTest(location)
            while let current = target, current.registeredDraggedTypes.isEmpty { target = current.superview }
            let before = owner.navigationActionPolicy(for: .init(url: dropped, isMainFrame: true, kind: .typed), in: surface)
            let entered = target?.draggingEntered(drop) ?? []
            let afterHover = owner.navigationActionPolicy(for: .init(url: dropped, isMainFrame: true, kind: .typed), in: surface)
            let prepared = target?.prepareForDragOperation(drop) ?? false
            let accepted = !entered.isEmpty && prepared && (target?.performDragOperation(drop) ?? false)
            target?.draggingExited(drop)
            await owner.session.waitForPendingCommands()
            return ["nativeDestination": target.map { NSStringFromClass(type(of: $0)) } ?? "missing", "accepted": accepted,
                "entered": entered.rawValue, "prepared": prepared, "ungrantedBeforeDrop": before == .cancel,
                "ungrantedAfterHover": afterHover == .cancel]
        }
        if operation == "restore-check" { try? await Task.sleep(for: .seconds(2)) }
        if let sheet = window.attachedSheet {
            captureView(sheet.contentView, to: captures.appendingPathComponent("open-panel-" + appearance + ".png"))
        }
        var result: [String: Any] = ["pid": getpid(), "tabCount": owner.session.snapshot?.tabs.count ?? 0,
            "fileTabs": owner.session.snapshot?.tabs.filter { $0.url.isFileURL }.count ?? 0,
            "windowNumber": window.windowNumber, "sheet": window.attachedSheet != nil,
            "menuTitles": NSApp.mainMenu?.items.map(\.title) ?? []]
        if let surface = owner.session.selectedSurface {
            result["isFile"] = surface.navigationState.committedURL?.isFileURL == true
            result["loading"] = surface.navigationState.isLoading
            result["document"] = await OrbitPerformanceProbe.evaluate(surface,
                "({title:document.title, contentType:document.contentType, embeds:[...document.querySelectorAll('embed')].map(e=>({type:e.type,src:e.src})), text:document.body?.innerText.slice(0,120)})") ?? [:]
            if operation == "inspect" || operation == "restore-check" {
                var events: [[String: String]] = []
                surface.onEngineEvent = { name, fields in
                    if ["before-browse", "load-error", "commit"].contains(name) { events.append(fields.merging(["event": name]) { a, _ in a }) }
                }
                if operation == "inspect" { surface.reload() }
                try? await Task.sleep(for: .seconds(2))
                result["events"] = events
                let (ok, treeData) = await surface.devToolsCall("Page.getFrameTree")
                if ok, let tree = try? JSONSerialization.jsonObject(with: treeData) as? [String: Any] {
                    result["tree"] = tree
                    func frames(_ node: [String: Any]) -> [String] {
                        let own = (node["frame"] as? [String: Any])?["id"] as? String
                        return (own.map { [$0] } ?? []) + (node["childFrames"] as? [[String: Any]] ?? []).flatMap(frames)
                    }
                    var inspections: [[String: Any]] = []
                    for id in frames(tree["frameTree"] as? [String: Any] ?? [:]) {
                        let params = try! JSONSerialization.data(withJSONObject: ["frameId": id, "worldName": "LocalFileProbe"])
                        let (created, worldData) = await surface.devToolsCall("Page.createIsolatedWorld", params: String(decoding: params, as: UTF8.self))
                        guard created, let world = try? JSONSerialization.jsonObject(with: worldData) as? [String: Any], let context = world["executionContextId"] as? Int else { continue }
                        let expression = "(() => {const all=[]; const visit=(r)=>{for(const e of r.querySelectorAll('*')){if(['PDF-VIEWER','EMBED','IFRAME'].includes(e.tagName))all.push({tag:e.tagName,html:e.outerHTML.slice(0,2000)});if(e.shadowRoot)visit(e.shadowRoot)}};visit(document);return {url:location.href,all,text:document.body?.innerText.slice(0,500)}})()"
                        let data = try! JSONSerialization.data(withJSONObject: ["expression": expression, "contextId": context, "returnByValue": true])
                        let (_, reply) = await surface.devToolsCall("Runtime.evaluate", params: String(decoding: data, as: UTF8.self))
                        if let json = try? JSONSerialization.jsonObject(with: reply) as? [String: Any] { inspections.append(json) }
                    }
                    result["frames"] = inspections
                }
            }
            let (ok, targets) = await surface.devToolsCall("Target.getTargets", params: "{}")
            if ok, let json = try? JSONSerialization.jsonObject(with: targets) { result["targets"] = json }
            if ["capture", "restore-check"].contains(operation), let snapshot = try? await surface.captureSnapshot(.init(width: 1024, documentGeneration: surface.documentGeneration)) {
                let bitmap = NSBitmapImageRep(cgImage: snapshot.image)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: captures.appendingPathComponent("pdf-" + appearance + ".png"))
                captureView(window.contentView, to: captures.appendingPathComponent("browser-" + appearance + ".png"))
            }
        }
        return result
    }

    private static func captureView(_ view: NSView?, to file: URL) {
        guard let view else { return }
        view.layoutSubtreeIfNeeded(); view.display()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
    }
}

@MainActor
private final class LocalFileDraggingInfo: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingPasteboard: NSPasteboard
    var draggingSource: Any? { nil }
    let draggingLocation: NSPoint
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { draggingLocation }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    init(window: NSWindow, pasteboard: NSPasteboard, location: NSPoint) {
        draggingDestinationWindow = window; draggingPasteboard = pasteboard; draggingLocation = location
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
        classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
