import AppKit

/// One passive overlay per window, attached only to the hovered page's presentation.
@MainActor
final class BrowserLinkStatus: NSView {
    private let capsule = DestinationLabel()
    var displayedAddress: String { capsule.stringValue }
    private weak var document: NSView?
    private var fading = false
    private var generation = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        capsule.wantsLayer = true
        capsule.layer?.cornerRadius = 12
        capsule.layer?.borderWidth = 1
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.13)
        shadow.shadowBlurRadius = 5
        shadow.shadowOffset = .zero
        capsule.shadow = shadow
        addSubview(capsule)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved,
                                                              .mouseEnteredAndExited], owner: self))
        updateColors()
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // Resolve the ink and the backing layer together. The page can
            // have a different appearance from the enclosing window.
            let fill = NSColor.controlBackgroundColor.blended(withFraction: 0.075, of: .labelColor)
                .flatMap { $0.usingColorSpace(.sRGB) } ?? .white
            let ink: NSColor = fill.brightnessComponent > 0.5 ? .black : .white
            capsule.layer?.backgroundColor = fill.withAlphaComponent(1).cgColor
            capsule.layer?.borderColor = ink.withAlphaComponent(0.10).cgColor
            capsule.setInk(ink.withAlphaComponent(0.74))
        }
    }

    static func address(_ url: URL) -> String {
        let value = url.absoluteString
        return url.scheme?.lowercased() == "https" ? String(value.dropFirst("https://".count)) : value
    }

    func show(_ url: URL, host: NSView, document: NSView) {
        generation += 1
        fading = false
        self.document = document
        if superview !== host {
            removeFromSuperview()
            frame = host.bounds
            host.addSubview(self, positioned: .above, relativeTo: document === host ? nil : document)
        }
        capsule.layer?.removeAnimation(forKey: "opacity")
        capsule.alphaValue = 1
        capsule.stringValue = Self.address(url)
        place()
    }

    func dismiss(from source: NSView? = nil, animated: Bool = false) {
        guard superview != nil, source == nil || document === source else { return }
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            guard !fading else { return }
            fading = true
            let current = generation
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                context.timingFunction = CAMediaTimingFunction(name: .default)
                capsule.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == current else { return }
                    self.dismiss()
                }
            }
            return
        }
        generation += 1
        removeFromSuperview()
        document = nil
        capsule.stringValue = ""
    }

    override func layout() {
        super.layout()
        place()
    }

    override func mouseMoved(with event: NSEvent) { place(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { dismiss(animated: true) }

    private func place(at location: NSPoint? = nil) {
        guard !fading, let document, let window else { return }
        let viewport = convert(document.bounds, from: document).intersection(bounds)
        let pointer = convert(location ?? window.mouseLocationOutsideOfEventStream, from: nil)
        let rect = Self.placement(in: viewport, width: capsule.preferredWidth, pointer: pointer)
        capsule.isHidden = rect.isEmpty
        guard !rect.isEmpty, rect != capsule.frame else { return }
        capsule.frame = rect
    }

    static func placement(in page: NSRect, width: CGFloat, pointer: NSPoint) -> NSRect {
        guard page.width >= 64, page.height >= 44 else { return .zero }
        var rect = NSRect(x: page.minX + 10, y: page.minY + 10, width: min(width, page.width - 20), height: 24)
        if rect.insetBy(dx: -10, dy: -10).contains(pointer) {
            if pointer.x < page.midX {
                rect.size.width = min(rect.width, page.maxX - pointer.x - 20)
                rect.origin.x = page.maxX - 10 - rect.width
            } else {
                rect.size.width = min(rect.width, pointer.x - page.minX - 20)
            }
        }
        return rect.width >= 44 ? rect : .zero
    }
}

/// Measure and draw with the same attributes. Native text field cells reserve
/// additional space for editing that can truncate an otherwise fitting URL.
private final class DestinationLabel: NSView {
    private var attributes: [NSAttributedString.Key: Any] = {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = .leftToRight
        style.lineBreakMode = .byTruncatingTail
        return [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .paragraphStyle: style]
    }()

    func setInk(_ color: NSColor) {
        attributes[.foregroundColor] = color
        needsDisplay = true
    }

    private(set) var preferredWidth: CGFloat = 0
    var stringValue = "" {
        didSet {
            preferredWidth = ceil((stringValue as NSString).size(withAttributes: attributes).width) + 18
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let text = stringValue as NSString
        let box = bounds.insetBy(dx: 9, dy: 4.5)
        if preferredWidth <= bounds.width {
            text.draw(at: box.origin, withAttributes: attributes)
        } else {
            text.draw(in: box, withAttributes: attributes)
        }
    }
}
