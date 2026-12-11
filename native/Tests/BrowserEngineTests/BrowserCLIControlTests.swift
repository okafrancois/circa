import CoreGraphics
import Foundation
import Testing
@testable import BrowserEngine

struct BrowserCLIControlTests {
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
