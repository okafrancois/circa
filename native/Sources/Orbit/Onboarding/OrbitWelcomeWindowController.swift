import AppKit
import BrowserCore
import BrowserShell
import SwiftUI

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
    var setup: OrbitSetupModel?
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
        window.minSize = NSSize(width: 740, height: 576)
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
        welcome.skip.isEnabled = false
        welcome.skip.target = self
        welcome.skip.action = #selector(skip)
        welcome.button.isEnabled = false
        welcome.button.target = self
        welcome.button.action = #selector(start)
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        window?.center()
        welcome.layoutSubtreeIfNeeded()
        welcome.playIntro()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func stageBrowserWindow(_ browser: NSWindow) {
        welcome.button.isEnabled = onStart != nil
        welcome.skip.isEnabled = onStart != nil
    }

    func releaseBrowserPreview() {}

    @objc private func start() {
        guard welcome.button.isEnabled, let setup, let window else { skip(); return }
        guard window.contentView === welcome else { return }
        let host = NSHostingView(rootView: OrbitSetupView(model: setup))
        host.sizingOptions = []
        host.frame = welcome.bounds
        host.autoresizingMask = [.width, .height]
        window.contentView = host
        setup.goBackToWelcome = { [weak self] in
            guard let self, let window = self.window else { return }
            window.contentView = self.welcome
        }
        setup.start()
    }

    @objc private func skip() {
        guard welcome.skip.isEnabled, let onStart else { return }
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
    let sky = NSImageView()
    let panel = NSView()
    let skip = NSButton()
    let mark = NSImageView()
    let headline = NSTextField(labelWithString: OrbitOnboardingText.windowTitle)
    let button = OrbitWelcomeButton(frame: .zero)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        sky.image = OrbitSetupArt.landscape
        sky.imageScaling = .scaleAxesIndependently
        sky.setAccessibilityElement(false)
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 20
        panel.layer?.cornerCurve = .continuous
        panel.layer?.shadowOpacity = 0.19
        panel.layer?.shadowRadius = 28
        panel.layer?.shadowOffset = CGSize(width: 0, height: -12)
        panel.layer?.borderWidth = 0.7
        skip.title = uiText("Skip setup")
        skip.isBordered = false
        skip.font = .systemFont(ofSize: 13, weight: .medium)
        skip.setAccessibilityIdentifier("welcome-skip")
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
        for view in [sky, panel, mark, headline, button, skip] { view.wantsLayer = true; addSubview(view) }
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
        let dark = OrbitAppearance.isDark(effectiveAppearance)
        panel.layer?.backgroundColor = NSColor(white: dark ? 0.14 : 1, alpha: 0.87).cgColor
        panel.layer?.borderColor = NSColor(white: 1, alpha: dark ? 0.22 : 0.85).cgColor
        skip.contentTintColor = Self.ink.withAlphaComponent(0.78)
        button.needsDisplay = true
    }

    override func layout() {
        super.layout()
        let width = max(bounds.width, bounds.height * 1672 / 941)
        let height = width * 941 / 1672
        sky.frame = NSRect(x: min(0, max(bounds.width - width, 0.75 * bounds.width + 108.5 - width * 0.728)),
                           y: (bounds.height - height) / 2, width: width, height: height)
        panel.frame = NSRect(x: bounds.midX - 217, y: bounds.midY - 177, width: 434, height: 354)
        mark.frame = NSRect(x: bounds.midX - 40, y: panel.frame.minY + 58, width: 80, height: 80)
        headline.frame = NSRect(x: panel.frame.minX + 8, y: panel.frame.minY + 158, width: 418, height: 39)
        let size = button.intrinsicContentSize
        button.frame = NSRect(x: bounds.midX - size.width / 2, y: panel.frame.minY + 228, width: size.width, height: size.height)
        skip.frame = NSRect(x: bounds.midX - 140, y: button.frame.maxY + 8, width: 280, height: 35)
    }

    func playIntro() {
        guard !OrbitMotionPreferences.prefersReducedMotion else { return }
        for (view, delay, duration) in [(sky, 0.0, 0.9), (panel, 0.82, 0.52), (mark, 0, 0.94),
                                       (headline, 1.02, 0.63), (button, 1.32, 0.75), (skip, 1.32, 0.75)] {
            OrbitOnboardingMotion.animate(view.layer, key: "opacity", from: 0, to: 1, duration: duration, delay: delay, removesAtEnd: true)
            if delay >= 1 {
                OrbitOnboardingMotion.animate(view.layer, key: "transform.translation.y", from: 18, to: 0,
                                              duration: duration, delay: delay, removesAtEnd: true)
            }
        }
        let rise = CAKeyframeAnimation(keyPath: "transform")
        rise.values = [CATransform3DMakeTranslation(0,207,0), CATransform3DMakeTranslation(0,98,0), CATransform3DIdentity]
            .enumerated().map { index, value in
                let scale: CGFloat = index == 2 ? 1 : 1.34
                return NSValue(caTransform3D: CATransform3DScale(CATransform3DTranslate(value, 40*(1-scale), 40*(1-scale), 0), scale, scale, 1))
            }
        rise.keyTimes = [0, 0.545, 1]
        rise.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.29, 0.51, 0.18, 0.90), OrbitOnboardingMotion.curve]
        rise.duration = 1.43
        mark.layer?.add(rise, forKey: "welcome.rise")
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
        NSSize(width: max(163, ceil(label.size().width) + 40), height: 39)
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
