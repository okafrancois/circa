import AppKit
import BrowserCore

/// Both a new installation and an interrupted setup hold the real browser until it is ready.
@MainActor
protocol OrbitFirstRunController: NSWindowController {
    func present()
    func stageBrowserWindow(_ browser: NSWindow)
    func releaseBrowserPreview()
}

extension OrbitOnboardingWindowController: OrbitFirstRunController {}

/// The first window needs no import inventory, iCloud lookup or preselected preferences.
@MainActor
final class OrbitWelcomeWindowController: NSWindowController, OrbitFirstRunController, NSWindowDelegate {
    let welcome: OrbitWelcomeView
    private var onStart: ((OrbitWelcomeWindowController) -> Void)?

    init(onStart: @escaping (OrbitWelcomeWindowController) -> Void) {
        let frame = NSRect(x: 0, y: 0, width: 1024, height: 640)
        welcome = OrbitWelcomeView(frame: frame)
        self.onStart = onStart
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.identifier = NSUserInterfaceItemIdentifier("circa-welcome")
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenNone]
        window.minSize = NSSize(width: 600, height: 400)
        window.animationBehavior = .none
        window.title = OrbitOnboardingText.windowTitle
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.toolbar = NSToolbar(identifier: "circa.welcome")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.appearance = OrbitAppearance.windowAppearance(for: .automatic)
        window.backgroundColor = OrbitWelcomeView.canvas
        window.contentView = welcome
        window.delegate = self
        welcome.button.isEnabled = false
        welcome.button.target = self
        welcome.button.action = #selector(start)
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func stageBrowserWindow(_ browser: NSWindow) {
        welcome.button.isEnabled = onStart != nil
    }

    func releaseBrowserPreview() {}

    @objc private func start() {
        guard welcome.button.isEnabled, let onStart else { return }
        self.onStart = nil
        onStart(self)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(self)
        return false
    }
}

@MainActor
final class OrbitWelcomeView: NSView {
    static let canvas = NSColor(name: nil) { appearance in
        let white = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.13 : 0.978
        return NSColor(srgbRed: white, green: white, blue: white, alpha: 1)
    }
    static let ink = NSColor(name: nil) { appearance in
        let white = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.94 : 0.12
        return NSColor(srgbRed: white, green: white, blue: white, alpha: 1)
    }
    let mark = NSImageView()
    let headline = NSTextField(labelWithString: OrbitOnboardingText.windowTitle)
    let button = OrbitWelcomeButton(frame: .zero)

    override init(frame: NSRect) {
        super.init(frame: frame)
        mark.imageScaling = .scaleProportionallyUpOrDown
        mark.setAccessibilityElement(false)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byClipping
        headline.maximumNumberOfLines = 1
        headline.attributedStringValue = NSAttributedString(string: OrbitOnboardingText.windowTitle, attributes: [
            .font: NSFont.systemFont(ofSize: 31, weight: .semibold), .kern: -0.9,
            .foregroundColor: Self.ink, .paragraphStyle: paragraph
        ])
        button.title = uiText("Get Started")
        button.keyEquivalent = "\r"
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityLabel(button.title)
        button.setAccessibilityIdentifier("welcome-start")
        for view in [mark, headline, button] { addSubview(view) }
        updateMark()
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateMark()
    }

    private func updateMark() {
        mark.image = OrbitInterfaceMark.welcome(for: effectiveAppearance)
        button.needsDisplay = true
    }

    override func layout() {
        super.layout()
        mark.frame = NSRect(x: bounds.midX - 42, y: bounds.midY - 140, width: 84, height: 84)
        let height = headline.intrinsicContentSize.height
        headline.frame = NSRect(x: 20, y: bounds.midY - 13 - height / 2, width: bounds.width - 40, height: height)
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY + 59, width: size.width, height: size.height)
    }
}

/// Keep AppKit's keyboard, press tracking, VoiceOver and focus ring on the neutral button.
@MainActor
final class OrbitWelcomeButton: NSButton {
    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        focusRingType = .exterior
        font = .systemFont(ofSize: 14, weight: .medium)
    }

    required init?(coder: NSCoder) { nil }

    private var label: NSAttributedString {
        NSAttributedString(string: title, attributes: [
            .font: font ?? NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: OrbitAppearance.isDark(effectiveAppearance) ? NSColor(white: 0.12, alpha: 1) : .white
        ])
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: max(140, ceil(label.size().width) + 40), height: 36)
    }

    private var pill: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 18, yRadius: 18) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { pill.fill() }

    override func draw(_ dirtyRect: NSRect) {
        OrbitWelcomeView.ink.withAlphaComponent(isHighlighted ? 0.8 : 1).setFill()
        pill.fill()
        let text = label
        text.draw(at: NSPoint(x: bounds.midX - text.size().width / 2, y: bounds.midY - text.size().height / 2))
    }
}
