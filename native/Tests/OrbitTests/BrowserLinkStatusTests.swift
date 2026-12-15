import AppKit
import Testing
@testable import Orbit

@MainActor
@Suite("Link destination overlay")
struct BrowserLinkStatusTests {
    @Test func preservesHostPortAndEscapedComponents() throws {
        let url = try #require(URL(string: "https://www.example.test:8443/path%20here?a=1#heading"))
        #expect(BrowserLinkStatus.address(url) == "www.example.test:8443/path%20here?a=1#heading")
        for value in ["http://example.test/", "mailto:hello@example.test", "tel:1234"] {
            let target = try #require(URL(string: value))
            #expect(BrowserLinkStatus.address(target) == value)
        }
    }

    @Test func followsDocumentInsetsAndAvoidsPointerWithoutOscillating() {
        let page = NSRect(x: 46, y: 120, width: 720, height: 440)
        let left = NSRect(x: 56, y: 130, width: 300, height: 24)
        let right = NSRect(x: 456, y: 130, width: 300, height: 24)
        #expect(BrowserLinkStatus.placement(in: page, width: 300, pointer: NSPoint(x: 60, y: 400)) == left)
        #expect(BrowserLinkStatus.placement(in: page, width: 300, pointer: NSPoint(x: 100, y: 150)) == right)
        #expect(BrowserLinkStatus.placement(in: page, width: 300, pointer: NSPoint(x: 460, y: 142)) == left)
        #expect(BrowserLinkStatus.placement(in: page, width: 4000, pointer: .zero).width == 700)
        let pointer = NSPoint(x: 306, y: 145)
        #expect(!BrowserLinkStatus.placement(in: page, width: 4000, pointer: pointer).contains(pointer))
        #expect(BrowserLinkStatus.placement(in: .zero, width: 300, pointer: .zero).isEmpty)
    }

    @Test func staleLeaveCannotHideANewerDestination() async throws {
        let first = NSView(), second = NSView(), status = BrowserLinkStatus(frame: .zero)
        let a = try #require(URL(string: "https://example.test/one"))
        let b = try #require(URL(string: "https://example.test/two"))
        status.show(a, host: first, document: first)
        status.dismiss(from: first, animated: true)
        status.show(b, host: second, document: second)
        status.dismiss(from: first)
        try await Task.sleep(for: .milliseconds(350))
        #expect(status.superview === second)
        #expect(status.displayedAddress == "example.test/two")
        #expect(status.hitTest(.zero) == nil)
        status.dismiss(from: second)
        #expect(status.superview == nil)
        #expect(status.displayedAddress.isEmpty)
    }
}
