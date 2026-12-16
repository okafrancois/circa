import AppKit
import BrowserCore
import ChromiumEngine
import CoreGraphics

/// Native hover qualification on a confined loopback fixture, without global pointer input.
@MainActor
enum OrbitLinkStatusProbe {
    static func run(_ application: OrbitApplication, owner: OrbitWindowController,
                    command: [String: String]) async -> [String: Any] {
        guard Bundle.main.bundleIdentifier == "lab.orbit.orbit.maintenance-hover",
              activeSyntheticDataGuard() != nil, let window = owner.window,
              let surface = owner.session.selectedSurface,
              surface.navigationState.committedURL?.scheme == "http",
              surface.navigationState.committedURL?.host == "127.0.0.1",
              let name = command["target"], ["top", "bottom", "blank"].contains(name) else {
            return ["refused": true]
        }
        application.confirmQuit = { .quit }
        let generation = surface.documentGeneration
        let expression = "(() => { const r = document.getElementById('\(name)').getBoundingClientRect(); return {x:r.x+r.width/2,y:r.y+r.height/2}; })()"
        guard let point = await OrbitPerformanceProbe.evaluate(surface, expression),
              let x = point["x"] as? Double, let y = point["y"] as? Double,
              x.isFinite, y.isFinite else { return ["missingTarget": true] }
        let host = surface.hostView
        guard x >= 0, y >= 0, x < host.bounds.width, y < host.bounds.height else {
            return ["outsideViewport": true]
        }
        let location = host.convert(NSPoint(x: x, y: host.isFlipped ? y : host.bounds.height - y), to: nil)
        guard let target = window.contentView?.hitTest(location), target.window === window,
              target.isDescendant(of: host), owner.session.selectedSurface === surface,
              surface.documentGeneration == generation, window.isKeyWindow, NSApp.isActive,
              (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true,
              let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window.windowNumber)) as? [[String: Any]],
              rows.contains(where: { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid()
                  && ($0[kCGWindowNumber as String] as? Int) == window.windowNumber }),
              let screen = NSScreen.screens.first else { return ["refused": true] }
        let pointOnScreen = window.convertPoint(toScreen: location)
        let pointer = CGPoint(x: pointOnScreen.x, y: screen.frame.maxY - pointOnScreen.y)
        // Warping alone generates no input; the move event is addressed only to this PID.
        guard CGWarpMouseCursorPosition(pointer) == .success,
              let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                  mouseCursorPosition: pointer, mouseButton: .left) else {
            return ["inputUnavailable": true]
        }
        event.flags = []
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
        event.postToPid(getpid())
        try? await Task.sleep(for: .milliseconds(350))
        return ["accepted": true, "pid": getpid(), "windowNumber": window.windowNumber,
                "displayedAddress": owner.linkStatus.displayedAddress,
                "attached": owner.linkStatus.superview != nil]
    }
}
