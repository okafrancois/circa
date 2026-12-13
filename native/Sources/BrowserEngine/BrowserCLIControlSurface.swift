import BrowserCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The outcome of a script the user's CLI ran in a page.
public struct BrowserCLIScriptResult: Sendable, Equatable {
    /// JSON encoding of the returned value: `null` for undefined or non-serializable values.
    public let valueJSON: String
    /// Set when the script threw; `valueJSON` is then `null`.
    public let exceptionMessage: String?

    public init(valueJSON: String, exceptionMessage: String? = nil) {
        self.valueJSON = valueJSON
        self.exceptionMessage = exceptionMessage
    }
}

/// The readable text of the document shown by a surface.
public struct BrowserCLIPageText: Sendable, Equatable {
    public let title: String
    public let url: String
    public let text: String

    public init(title: String, url: String, text: String) {
        self.title = title
        self.url = url
        self.text = text
    }
}

/// One key press, named with DOM `KeyboardEvent.key` values.
public struct BrowserCLIKeyEvent: Sendable, Equatable {
    /// For example `Enter`, `Escape`, `Tab`, `Backspace`, `ArrowDown`, `a` or a space.
    public let key: String
    /// Any of `meta`, `shift`, `ctrl` (or `control`), `alt` (or `option`).
    public let modifiers: [String]

    public init(key: String, modifiers: [String] = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

/// Which documents command-line control may act on. An allowlist: web pages and the blank page
/// only. Browser pages, extensions, local files, developer tools, `view-source:`, `data:` and
/// `blob:` documents, and any scheme added later, stay out of reach.
public enum BrowserCLIControlPolicy {
    public enum Access: Sendable, Equatable {
        case allowed
        /// No document committed yet.
        case notReady
        /// The document shown, or the one about to replace it, is outside the allowlist.
        case restricted
    }

    public static func allows(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https": true
        case "about": url.absoluteString.lowercased() == "about:blank"
        default: false
        }
    }

    /// Judges the main frame as the engine itself describes it. `unreachableURL` is set on the
    /// internal error page an engine shows in place of a page it could not load.
    @TaskLocal public static var evaluationTimeoutMs: Int?
    @TaskLocal public static var requestAllowsURL: (@Sendable (URL) -> Bool)?

    public static func allowsMainFrame(url: String?, unreachableURL: String?) -> Bool {
        guard (unreachableURL ?? "").isEmpty, let url = url.flatMap(URL.init(string:)) else { return false }
        return allows(url) && (requestAllowsURL?(url) ?? true)
    }

    /// `pending` holds every address the surface may be heading to; nil entries are ignored.
    public static func access(committed: URL?, pending: [URL?]) -> Access {
        guard (pending + [committed]).compactMap({ $0 }).allSatisfy({ allows($0) && (requestAllowsURL?($0) ?? true) }) else {
            return .restricted
        }
        return committed == nil ? .notReady : .allowed
    }
}

public enum BrowserCLIControlError: Error, LocalizedError, Sendable, Equatable {
    /// The surface cannot run the request (disposed, not ready, or unsupported by the engine).
    case unavailable(String)
    /// The document is outside `BrowserCLIControlPolicy`. Carries no page detail on purpose.
    case restrictedPage
    case javascriptException(String)
    case dialogOpen
    case executionTimeout
    case screenshotFailed(String)
    case inputFailed(String)
    /// Chromium retired the surface while acknowledging a dispatched mouse release.
    case closedAfterClick

    public var errorDescription: String? {
        switch self {
        case .closedAfterClick: "The tab closed after dispatch. Check the opener before retrying."
        case .dialogOpen: "A JavaScript dialog is open. Use dialog status, accept or dismiss with --tab <id>."
        case .executionTimeout: "JavaScript exceeded the evaluation timeout."
        case .restrictedPage: "This page is restricted: command-line control only acts on http and https pages."
        case .unavailable(let message), .javascriptException(let message),
             .screenshotFailed(let message), .inputFailed(let message):
            message
        }
    }
}

/// Page interaction and inspection for the user-enabled CLI control. Coordinates are CSS pixels
/// of the page viewport. Engines check `cliRequireControllableDocument` before and after every
/// call into the page, because the user or the page can change the document between two steps; a
/// result obtained from a document that became restricted is discarded.
@MainActor
public protocol BrowserCLIControlSurface: BrowserEngineSurface {
    /// Chromium supplies native document and diagnostic activity. Other engines use state sampling.
    func cliObserve(id: UUID, network: Bool, console: Bool, detailed: Bool, receive: @escaping @MainActor (BrowserCLIEvent) -> Void) async throws -> Bool
    func cliStopObserving(id: UUID)
    /// Map Chromium accessibility nodes back to document refs. Nil indicates a DOM-only engine.
    func cliFindAccessible(role: String, name: String?, limit: Int, firstID: Int, register: String) async throws -> BrowserCLIAXResult?
    /// Unfreezes the page and brings back one discarded to save memory. True when a discarded
    /// page started to reload: `documentGeneration` changes once its new document commits.
    func cliWakePage() throws -> Bool
    /// Whether the tab shows the engine's own error page in place of a page it could not load.
    func cliShowsLoadError() async -> Bool
    /// The address `goBack` (or `goForward`) would show; nil when there is none.
    func cliHistoryDestination(forward: Bool) -> URL?
    /// Evaluates `expression` in the page's main world, as a console would.
    func cliEvaluateJavaScript(_ expression: String, awaitPromise: Bool) async throws -> BrowserCLIScriptResult
    /// Readable text of the document, at most `maxChars` characters.
    func cliReadPageText(maxChars: Int) async throws -> BrowserCLIPageText
    /// A left click (move, press, release) at viewport coordinates.
    func cliPositionPointer(x: Double, y: Double) async throws
    func cliDispatchDrag(x: Double, y: Double, toX: Double, toY: Double) async throws
    /// Evaluate a browser-generated operation inside a unique, origin-pinned child document.
    func cliFrameOperation(origin: String, name: String?, script: String) async throws -> BrowserCLIScriptResult
    func cliDispatchClick(x: Double, y: Double) async throws
    /// Inserts text at the focused element, as an input method commit would.
    func cliInsertText(_ text: String) async throws
    func cliDispatchKeyPress(_ event: BrowserCLIKeyEvent) async throws
    /// Each request captures one bounded region. Refuse a different document or grid
    /// after the first tile, with no persistent capture state between requests.
    func cliCapturePNGTile(index: Int, source: String?) async throws -> (region: CLIControlTileRegion, source: String, png: Data)
    /// PNG of the viewport, or of the whole document when `fullPage`; `width` scales the output.
    func cliCapturePNGScreenshot(fullPage: Bool, width: Int?) async throws -> Data
}

public extension BrowserCLIControlSurface {
    func cliCapturePNGTile(index: Int, source: String?) async throws -> (region: CLIControlTileRegion, source: String, png: Data) {
        throw BrowserCLIControlError.unavailable("Tiled screenshots require Chromium.")
    }
    func cliShowsLoadError() async -> Bool { false }
    func cliObserve(id: UUID, network: Bool, console: Bool, detailed: Bool, receive: @escaping @MainActor (BrowserCLIEvent) -> Void) async throws -> Bool { false }
    func cliDispatchDrag(x: Double, y: Double, toX: Double, toY: Double) async throws {
        throw BrowserCLIControlError.unavailable("Pointer drags require Chromium.")
    }
    func cliFrameOperation(origin: String, name: String?, script: String) async throws -> BrowserCLIScriptResult {
        throw BrowserCLIControlError.unavailable("Explicit frame targeting requires Chromium.")
    }
    func cliPositionPointer(x: Double, y: Double) async throws {}
    func cliStopObserving(id: UUID) {}
    func cliFindAccessible(role: String, name: String?, limit: Int, firstID: Int, register: String) async throws -> BrowserCLIAXResult? { nil }

    /// Judged on the committed document and on every pending destination the surface reports.
    var cliAccess: BrowserCLIControlPolicy.Access {
        let state = navigationState
        return BrowserCLIControlPolicy.access(committed: state.committedURL, pending: [currentURL, state.url])
    }

    func cliRequireControllableDocument() throws {
        try Task.checkCancellation()
        switch cliAccess {
        case .allowed: break
        case .notReady: throw BrowserCLIControlError.unavailable("The page is not ready yet")
        case .restricted: throw BrowserCLIControlError.restrictedPage
        }
    }
}

/// Engine-neutral description of a key press, from which adapters build native or DOM events.
public struct BrowserCLIKeyDescriptor: Sendable, Equatable {
    /// DOM `KeyboardEvent.key`.
    public let key: String
    /// DOM `KeyboardEvent.code`; empty when the key has no fixed physical position.
    public let code: String
    public let windowsVirtualKeyCode: Int
    /// macOS virtual key code; 0 when unknown.
    public let nativeVirtualKeyCode: Int
    /// The text the key produces; empty for keys that produce none or when a command modifier
    /// turns the press into a shortcut.
    public let text: String
    /// DevTools protocol bitmask: alt 1, ctrl 2, meta 4, shift 8.
    public let modifiers: Int

    public var alt: Bool { modifiers & 1 != 0 }
    public var ctrl: Bool { modifiers & 2 != 0 }
    public var meta: Bool { modifiers & 4 != 0 }
    public var shift: Bool { modifiers & 8 != 0 }

    /// Chromium does not translate raw macOS Command chords into editor actions.
    /// Keep clipboard commands out of the automation surface.
    public var editingCommand: String? {
        guard meta, !alt, !ctrl else { return nil }
        switch key.lowercased() {
        case "a" where !shift: return "selectAll"
        case "z": return shift ? "redo" : "undo"
        case "arrowleft": return shift ? "moveToBeginningOfLineAndModifySelection" : "moveToBeginningOfLine"
        case "arrowright": return shift ? "moveToEndOfLineAndModifySelection" : "moveToEndOfLine"
        case "arrowup": return shift ? "moveToBeginningOfDocumentAndModifySelection" : "moveToBeginningOfDocument"
        case "arrowdown": return shift ? "moveToEndOfDocumentAndModifySelection" : "moveToEndOfDocument"
        default: return nil
        }
    }

    /// Nil for an empty key, a key name it does not know, or an unknown modifier.
    public init?(_ event: BrowserCLIKeyEvent) {
        var mask = 0
        for modifier in event.modifiers {
            switch modifier.lowercased() {
            case "alt", "option": mask |= 1
            case "ctrl", "control": mask |= 2
            case "meta", "cmd", "command": mask |= 4
            case "shift": mask |= 8
            default: return nil
            }
        }
        let command = mask & (2 | 4) != 0
        if let named = Self.named[event.key.lowercased()] {
            key = named.key
            code = named.code
            windowsVirtualKeyCode = named.windows
            nativeVirtualKeyCode = named.native
            text = command ? "" : named.text
            modifiers = mask
            return
        }
        guard event.key.count == 1, let character = event.key.first,
              !character.isNewline, !(character.unicodeScalars.first?.properties.generalCategory == .control) else { return nil }
        let shifted = mask & 8 != 0
        let produced = shifted && character.isLowercase ? character.uppercased() : String(character)
        key = produced
        let lower = character.lowercased()
        if let ascii = lower.unicodeScalars.first?.value, lower.count == 1, (97...122).contains(ascii) {
            code = "Key" + lower.uppercased()
            windowsVirtualKeyCode = Int(ascii) - 32
        } else if let ascii = character.unicodeScalars.first?.value, (48...57).contains(ascii) {
            code = "Digit" + String(character)
            windowsVirtualKeyCode = Int(ascii)
        } else {
            code = ""
            windowsVirtualKeyCode = 0
        }
        nativeVirtualKeyCode = Self.nativeCharacterCodes[lower] ?? 0
        text = command ? "" : produced
        modifiers = mask
    }

    private struct Named {
        let key: String, code: String, windows: Int, native: Int, text: String
    }

    private static let named: [String: Named] = {
        let enter = Named(key: "Enter", code: "Enter", windows: 13, native: 36, text: "\r")
        let space = Named(key: " ", code: "Space", windows: 32, native: 49, text: " ")
        let escape = Named(key: "Escape", code: "Escape", windows: 27, native: 53, text: "")
        return [
            "enter": enter, "return": enter,
            "escape": escape, "esc": escape,
            "tab": Named(key: "Tab", code: "Tab", windows: 9, native: 48, text: ""),
            "backspace": Named(key: "Backspace", code: "Backspace", windows: 8, native: 51, text: ""),
            "delete": Named(key: "Delete", code: "Delete", windows: 46, native: 117, text: ""),
            "space": space, " ": space,
            "arrowup": Named(key: "ArrowUp", code: "ArrowUp", windows: 38, native: 126, text: ""),
            "arrowdown": Named(key: "ArrowDown", code: "ArrowDown", windows: 40, native: 125, text: ""),
            "arrowleft": Named(key: "ArrowLeft", code: "ArrowLeft", windows: 37, native: 123, text: ""),
            "arrowright": Named(key: "ArrowRight", code: "ArrowRight", windows: 39, native: 124, text: ""),
            "home": Named(key: "Home", code: "Home", windows: 36, native: 115, text: ""),
            "end": Named(key: "End", code: "End", windows: 35, native: 119, text: ""),
            "pageup": Named(key: "PageUp", code: "PageUp", windows: 33, native: 116, text: ""),
            "pagedown": Named(key: "PageDown", code: "PageDown", windows: 34, native: 121, text: ""),
        ]
    }()

    /// macOS virtual key codes of the ANSI letters and digits.
    private static let nativeCharacterCodes: [String: Int] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
        "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
        "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35,
        "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
    ]
}

public enum BrowserCLIPNG {
    /// Encodes a captured image as PNG.
    public static func encode(_ image: CGImage) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            throw BrowserCLIControlError.screenshotFailed("PNG encoder unavailable")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw BrowserCLIControlError.screenshotFailed("PNG encoding failed")
        }
        return output as Data
    }

    /// The output width a caller asked for, validated.
    public static func width(_ requested: Int?) throws -> CGFloat? {
        guard let requested else { return nil }
        guard (1...16384).contains(requested) else {
            throw BrowserCLIControlError.screenshotFailed("Screenshot width must be between 1 and 16384")
        }
        return CGFloat(requested)
    }
}
