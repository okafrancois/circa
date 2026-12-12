import CoreGraphics
import Foundation
import Testing
@testable import BrowserEngine

struct BrowserCLIControlTests {
    static let restricted = [
        "chrome://password-manager/passwords", "chrome://settings", "chrome-extension://abcdef/popup.html", "chrome-untrusted://x/",
        "chrome-error://chromewebdata/", "file:///etc/passwd", "devtools://devtools/bundled/inspector.html",
        "view-source:https://example.com/", "data:text/html,hi", "blob:https://example.com/1234", "about:srcdoc", "about:settings",
        "about:blank#x", "javascript:alert(1)", "filesystem:https://example.com/x", "ftp://example.com/", "orbit://internal", "relative/path",
    ]

    @Test("Control is allowed on http, https and the blank page only", arguments: restricted)
    func policyRestricts(_ text: String) throws {
        let url = try #require(URL(string: text)), web = try #require(URL(string: "https://example.com/"))
        #expect(!BrowserCLIControlPolicy.allows(url))
        #expect(BrowserCLIControlPolicy.access(committed: url, pending: [web]) == .restricted)
        #expect(BrowserCLIControlPolicy.access(committed: web, pending: [web, url]) == .restricted)
        #expect(BrowserCLIControlPolicy.access(committed: nil, pending: [url]) == .restricted)
        #expect(!BrowserCLIControlPolicy.allowsMainFrame(url: text, unreachableURL: nil))
    }

    @Test("Web pages are allowed once committed; an error page in their place is not")
    func policyAllows() throws {
        for text in ["https://example.com/a?b#c", "HTTP://EXAMPLE.com", "about:blank"] {
            let url = try #require(URL(string: text))
            #expect(BrowserCLIControlPolicy.allows(url))
            #expect(BrowserCLIControlPolicy.access(committed: url, pending: [nil, url]) == .allowed)
            #expect(BrowserCLIControlPolicy.access(committed: nil, pending: [url]) == .notReady)
            #expect(BrowserCLIControlPolicy.allowsMainFrame(url: text, unreachableURL: nil))
            #expect(BrowserCLIControlPolicy.allowsMainFrame(url: text, unreachableURL: ""))
            #expect(!BrowserCLIControlPolicy.allowsMainFrame(url: text, unreachableURL: "https://example.com/down"))
        }
        #expect(!BrowserCLIControlPolicy.allowsMainFrame(url: nil, unreachableURL: nil))
    }

    @Test("Raw Command shortcuts carry only supported editing actions")
    func commandEditing() {
        func action(_ key: String, _ modifiers: [String] = ["meta"]) -> String? {
            BrowserCLIKeyDescriptor(.init(key: key, modifiers: modifiers))?.editingCommand
        }
        #expect(action("a") == "selectAll")
        #expect(action("z") == "undo")
        #expect(action("Z", ["shift", "meta"]) == "redo")
        #expect(action("ArrowLeft") == "moveToBeginningOfLine")
        #expect(action("ArrowRight", ["shift", "meta"]) == "moveToEndOfLineAndModifySelection")
        #expect(action("a", ["ctrl"]) == nil)
        #expect(action("v") == nil)
    }

    @Test("Named keys map to DOM names and both virtual key codes")
    func namedKeys() throws {
        let enter = try #require(BrowserCLIKeyDescriptor(BrowserCLIKeyEvent(key: "Return")))
        #expect(enter.key == "Enter" && enter.code == "Enter" && enter.windowsVirtualKeyCode == 13)
        #expect(enter.nativeVirtualKeyCode == 36 && enter.text == "\r" && enter.modifiers == 0)
        let down = try #require(BrowserCLIKeyDescriptor(BrowserCLIKeyEvent(key: "ArrowDown")))
        #expect(down.key == "ArrowDown" && down.windowsVirtualKeyCode == 40 && down.nativeVirtualKeyCode == 125 && down.text.isEmpty)
        let space = try #require(BrowserCLIKeyDescriptor(BrowserCLIKeyEvent(key: " ")))
        #expect(space.code == "Space" && space.text == " ")
    }

    @Test("Printable characters carry text unless a command modifier makes a shortcut")
    func printable() throws {
        let a = try #require(BrowserCLIKeyDescriptor(BrowserCLIKeyEvent(key: "a")))
        #expect(a.code == "KeyA" && a.windowsVirtualKeyCode == 65 && a.nativeVirtualKeyCode == 0 && a.text == "a")
        let shifted = try #require(BrowserCLIKeyDescriptor(BrowserCLIKeyEvent(key: "a", modifiers: ["shift"])))
        #expect(shifted.key == "A" && shifted.text == "A" && shifted.modifiers == 8)
        let shortcut = try #require(BrowserCLIKeyDescriptor(BrowserCLIKeyEvent(key: "l", modifiers: ["meta", "alt", "ctrl"])))
        #expect(shortcut.modifiers == 7 && shortcut.text.isEmpty && shortcut.meta && shortcut.alt && shortcut.ctrl)
        let digit = try #require(BrowserCLIKeyDescriptor(BrowserCLIKeyEvent(key: "7")))
        #expect(digit.code == "Digit7" && digit.windowsVirtualKeyCode == 55 && digit.nativeVirtualKeyCode == 26)
    }

    @Test("Unknown keys and modifiers are refused")
    func refused() {
        #expect(BrowserCLIKeyDescriptor(BrowserCLIKeyEvent(key: "")) == nil)
        #expect(BrowserCLIKeyDescriptor(BrowserCLIKeyEvent(key: "Hyper")) == nil)
        #expect(BrowserCLIKeyDescriptor(BrowserCLIKeyEvent(key: "a", modifiers: ["fn"])) == nil)
    }

    @Test("Screenshots encode as PNG and refuse absurd widths")
    func png() throws {
        let context = try #require(CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let data = try BrowserCLIPNG.encode(image)
        #expect(data.prefix(8) == Data([137, 80, 78, 71, 13, 10, 26, 10]))
        #expect(try BrowserCLIPNG.width(nil) == nil)
        #expect(try BrowserCLIPNG.width(800) == 800)
        #expect(throws: BrowserCLIControlError.self) { try BrowserCLIPNG.width(0) }
    }
}
