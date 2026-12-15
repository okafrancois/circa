import AppKit
import OrbitChromiumBridge
import ObjectiveC.runtime
import UniformTypeIdentifiers

/// Blink decides whether a file goes to a form, an editor, a drop handler or the browser.
/// Remember only the native file for the latter case. Hover never authorizes navigation.
@MainActor
enum ChromiumFileDrop {
    nonisolated static let rendererDrag = NSPasteboard.PasteboardType("org.chromium.chromium-renderer-initiated-drag")

    struct Pending {
        let file: URL
        let generation: UInt64
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))

        init?(_ board: NSPasteboard, generation: UInt64) {
            guard board.types?.contains(rendererDrag) == false,
                  let item = board.pasteboardItems?.first, item.types.contains(.fileURL),
                  let value = item.string(forType: .fileURL), let url = URL(string: value), url.isFileURL else { return nil }
            file = url
            self.generation = generation
        }
    }

    private static var installed: Set<ObjectIdentifier> = []

    static func install(in view: NSView) {
        let type: AnyClass = object_getClass(view)!
        if !installed.contains(ObjectIdentifier(type)), view.registeredDraggedTypes.contains(.fileURL) {
            installed.insert(ObjectIdentifier(type))
            installImagePromise(on: type)
            installFileFallback(on: type)
        }
        for child in view.subviews { install(in: child) }
    }

    private static func host(of target: NSView) -> ChromiumHostView? {
        var ancestor: NSView? = target
        while let view = ancestor {
            if let host = view as? ChromiumHostView { return host }
            ancestor = view.superview
        }
        return nil
    }

    private static func installFileFallback(on type: AnyClass) {
        let selector = #selector(NSView.performDragOperation(_:))
        guard let method = class_getInstanceMethod(type, selector) else { return }
        typealias Perform = @convention(c) (AnyObject, Selector, AnyObject) -> ObjCBool
        let perform = unsafeBitCast(method_getImplementation(method), to: Perform.self)
        let block: @convention(block) (NSView, AnyObject) -> ObjCBool = { target, sender in
            MainActor.assumeIsolated {
                guard let host = host(of: target), let surface = host.surface,
                      let info = sender as? any NSDraggingInfo else { return perform(target, selector, sender) }
                host.pendingFileDrop = Pending(info.draggingPasteboard, generation: surface.documentGeneration)
                let accepted = perform(target, selector, sender)
                if !accepted.boolValue { host.pendingFileDrop = nil }
                return accepted
            }
        }
        class_replaceMethod(type, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }

    private static func installImagePromise(on type: AnyClass) {
        let selector = #selector(NSView.draggingEntered(_:))
        guard let method = class_getInstanceMethod(type, selector) else { return }
        typealias Enter = @convention(c) (AnyObject, Selector, AnyObject) -> UInt
        let enter = unsafeBitCast(method_getImplementation(method), to: Enter.self)
        let block: @convention(block) (NSView, AnyObject) -> UInt = { target, sender in
            MainActor.assumeIsolated {
                guard let host = host(of: target), let info = sender as? any NSDraggingInfo else {
                    return enter(target, selector, sender)
                }
                host.pendingFileDrop = nil
                guard let image = ImagePromise(info.draggingPasteboard) else { return enter(target, selector, sender) }
                return enter(target, selector, ImageDrag(sender: sender, board: image))
            }
        }
        class_replaceMethod(type, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }
}

// Chromium reads the pasteboard once, on entry. Supply a filename for an anonymous
// image promise so the renderer can expose a File alongside its HTML and URL. Leave
// the system pasteboard untouched and let Chromium filter the bytes for the target.
private final class ImageDrag: NSObject {
    private let sender: AnyObject
    @objc let draggingPasteboard: ImagePromise
    init(sender: AnyObject, board: ImagePromise) { self.sender = sender; draggingPasteboard = board }
    override func forwardingTarget(for selector: Selector!) -> Any? { sender }
}

private final class ImagePromise: NSObject {
    private static let disposition = NSPasteboard.PasteboardType("org.chromium.content-disposition")
    private let board: NSPasteboard
    private let filename: String
    @objc let types: [NSPasteboard.PasteboardType]

    init?(_ board: NSPasteboard) {
        guard let types = board.types, !types.contains(.fileURL), !types.contains(Self.disposition),
              types.contains(.init("org.chromium.image-html")), types.contains(.URL),
              types.contains(ChromiumFileDrop.rendererDrag),
              let identifier = board.string(forType: .init("com.apple.pasteboard.promised-file-content-type")),
              types.contains(.init(identifier)), let type = UTType(identifier), type.conforms(to: .image),
              let ext = type.preferredFilenameExtension else { return nil }
        self.board = board
        self.types = types + [Self.disposition]
        filename = "image." + ext
    }

    @objc(stringForType:) func string(forType type: NSPasteboard.PasteboardType) -> String? {
        type == Self.disposition ? "attachment; filename=" + filename : board.string(forType: type)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? { board }
}

extension ChromiumSurface {
    // Blink sets a file input from paths only. For a pathless image promise, use the
    // File exposed by the trusted drop in this frame, respecting page cancellation.
    // Never fetch a URL or pass an image through a page-callable native binding.
    func installWebImageDrop() {
        let source = #"""
        (() => {
          const field = event => {
            if (!event.isTrusted || event.defaultPrevented) return;
            const types = event.dataTransfer.types;
            if (!types.includes('Files') || !types.includes('text/html') || !types.includes('text/uri-list')) return;
            const input = event.composedPath()[0];
            return input instanceof HTMLInputElement && input.type === 'file' &&
              !input.matches(':disabled') && !input.webkitdirectory && input;
          };
          addEventListener('dragover', event => {
            if (field(event)) event.preventDefault();
          });
          addEventListener('drop', event => {
            const input = field(event);
            if (!input) return;
            const files = event.dataTransfer.files;
            if (files.length !== 1 || !files[0].type.startsWith('image/')) return;
            event.preventDefault();
            const selection = new DataTransfer();
            selection.items.add(files[0]);
            input.files = selection.files;
            input.dispatchEvent(new Event('input', {bubbles:true, composed:true}));
            input.dispatchEvent(new Event('change', {bubbles:true}));
          });
        })();
        """#
        guard let data = try? JSONSerialization.data(withJSONObject: [
            "source": source, "worldName": "OrbitImageDrop"
        ]) else { return }
        _ = ACRExecuteDevToolsMethod(token, "Page.addScriptToEvaluateOnNewDocument", String(decoding: data, as: UTF8.self))
    }
}
