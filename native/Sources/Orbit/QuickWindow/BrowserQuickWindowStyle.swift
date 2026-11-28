import AppKit
import BrowserShell

extension OrbitTokens.Metrics.QuickWindow {
    static let minimumSize = NSSize(width: 480, height: 240)
    static let addressLeadingInset: CGFloat = 86
    static let controlGap: CGFloat = 8
    static let trailingInset: CGFloat = 7.25
    /// Separate accessible disclosure hit target within the Open-in button group.
    static let disclosureWidth: CGFloat = 28
    static let cascadeOffset: CGFloat = 24
    static let sourceBadgeHeight: CGFloat = 23
    static let sourceBadgeLeadingInset: CGFloat = 4
    static let pillActionButtonSize: CGFloat = 24
    static let pillActionTrailingInset: CGFloat = 4
    static let pillActionGap: CGFloat = 2
}

/// Orbit's LittleBrowserWindow inherits NSPanel and presents through
/// makeKeyAndOrderFront: . AppKit owns the window animation; there is
/// no additional content-layer zoom or alpha animation on this path.
@MainActor
final class BrowserQuickWindowPanel: NSPanel {
    override func sendEvent(_ event: NSEvent) {
        OrbitUnsavedInputGuard.keyDown(in: self, event: event)
        super.sendEvent(event)
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        if accepted { OrbitUnsavedInputGuard.prepare(firstResponder) }
        return accepted
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Padded capsule button cell for the source Space chip inside the address pill.
final class BrowserQuickWindowSourceBadgeCell: NSButtonCell {
    static let leadingPadding: CGFloat = 7
    static let trailingPadding: CGFloat = 9
    static let imageTitleSpacing: CGFloat = 5
    static let maxImageSide: CGFloat = 13

    override func cellSize(forBounds rect: NSRect) -> NSSize {
        let hasImage = image != nil
        let imageWidth: CGFloat = hasImage ? min(image!.size.width, Self.maxImageSide) : 0
        let gap: CGFloat = hasImage && !title.isEmpty ? Self.imageTitleSpacing : 0
        let titleWidth = title.isEmpty ? 0 : ceil((title as NSString).size(withAttributes: [.font: font ?? BrandTextStyle.ui.font(size: 12, weight: .medium)]).width)
        let width = Self.leadingPadding + imageWidth + gap + titleWidth + Self.trailingPadding
        return NSSize(width: min(width, rect.width), height: OrbitTokens.Metrics.QuickWindow.sourceBadgeHeight)
    }

    override func imageRect(forBounds rect: NSRect) -> NSRect {
        guard let image else { return .zero }
        let side = min(max(image.size.width, image.size.height), Self.maxImageSide)
        let width = min(image.size.width, side)
        let height = min(image.size.height, side)
        return NSRect(x: rect.minX + Self.leadingPadding,
                      y: floor(rect.minY + (rect.height - height) / 2),
                      width: width, height: height)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        let imageFrame = imageRect(forBounds: rect)
        let textX = imageFrame.isEmpty ? rect.minX + Self.leadingPadding : imageFrame.maxX + Self.imageTitleSpacing
        let maxWidth = max(0, rect.maxX - Self.trailingPadding - textX)
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? BrandTextStyle.ui.font(size: 12, weight: .medium)]
        let height = ceil(("Ag" as NSString).size(withAttributes: attributes).height)
        return NSRect(x: textX, y: floor(rect.minY + (rect.height - height) / 2), width: maxWidth, height: height)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        if let image {
            let rect = imageRect(forBounds: cellFrame)
            if image.isTemplate {
                let tint = (controlView as? NSButton)?.contentTintColor ?? NSColor.white.withAlphaComponent(0.84)
                OrbitGlyph.draw(image, centeredIn: rect, tint: tint, in: controlView)
            } else {
                image.draw(in: rect)
            }
        }
        guard !title.isEmpty else { return }
        let tint = (controlView as? NSButton)?.contentTintColor ?? NSColor.white.withAlphaComponent(0.84)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? BrandTextStyle.ui.font(size: 12, weight: .medium),
            .foregroundColor: tint,
            .paragraphStyle: paragraph
        ]
        (title as NSString).draw(in: titleRect(forBounds: cellFrame), withAttributes: attributes)
    }
}

/// Uses dynamic tokens when the appearance changes while a Little Circa is open.
@MainActor
final class BrowserQuickWindowAddressField: NSTextField {
    var onActivate: (() -> Void)?
    var cursorControls: [NSView] = []

    /// Sibling controls overlap the pill's background, but never its text cursor region.
    var textCursorRects: [NSRect] {
        var regions = [visibleRect]
        for control in cursorControls where !control.isHiddenOrHasHiddenAncestor {
            let exclusion = convert(control.bounds, from: control)
            regions = regions.flatMap { rect -> [NSRect] in
                guard rect.intersects(exclusion) else { return [rect] }
                return [NSRect(x: rect.minX, y: rect.minY, width: max(0, exclusion.minX - rect.minX), height: rect.height),
                        NSRect(x: max(rect.minX, exclusion.maxX), y: rect.minY,
                               width: max(0, rect.maxX - exclusion.maxX), height: rect.height)].filter { !$0.isEmpty }
            }
        }
        return regions.filter { !$0.isEmpty }
    }

    /// Safe horizontal span for the host label between visible leading and trailing pill controls.
    var domainSafeHorizontalRange: (minX: CGFloat, maxX: CGFloat) {
        var leftEdge: CGFloat = 10
        var rightEdge: CGFloat = bounds.width - 10
        let midpoint = bounds.midX
        for control in cursorControls where !control.isHiddenOrHasHiddenAncestor {
            let rect = convert(control.bounds, from: control)
            guard rect.intersects(bounds) else { continue }
            if rect.midX < midpoint {
                leftEdge = max(leftEdge, rect.maxX + 8)
            } else {
                rightEdge = min(rightEdge, rect.minX - 8)
            }
        }
        return (leftEdge, max(leftEdge, rightEdge))
    }

    override func resetCursorRects() {
        for rect in textCursorRects { addCursorRect(rect, cursor: .iBeam) }
    }
    override func mouseDown(with event: NSEvent) {
        if let onActivate { onActivate() } else { super.mouseDown(with: event) }
    }

    override var wantsUpdateLayer: Bool { false }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateLayer() }
    override func layout() { super.layout(); updateLayer(); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        guard !stringValue.isEmpty, currentEditor() == nil else { super.draw(dirtyRect); return }
        let url = URL(string: stringValue)
        let text = url?.host ?? stringValue
        let font = self.font ?? BrandTextStyle.ui.font(size: 13, weight: .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingMiddle
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor ?? NSColor.white.withAlphaComponent(0.80),
            .paragraphStyle: paragraph
        ]
        let measured = (text as NSString).size(withAttributes: attributes)
        let height = ceil(measured.height)
        let safe = domainSafeHorizontalRange
        let availableWidth = max(0, safe.maxX - safe.minX)
        guard availableWidth > 0 else { return }
        // Keep the host optically centred in the pill when it fits cleanly between controls;
        // otherwise clamp within the unobstructed span so it never overlaps badge or buttons.
        let symmetricMargin = max(safe.minX, bounds.width - safe.maxX)
        let centeredWidth = bounds.width - symmetricMargin * 2
        let drawX: CGFloat
        let drawWidth: CGFloat
        if ceil(measured.width) <= centeredWidth {
            drawX = symmetricMargin
            drawWidth = centeredWidth
        } else {
            drawX = safe.minX
            drawWidth = availableWidth
        }
        (text as NSString).draw(in: NSRect(x: drawX, y: floor((bounds.height - height) / 2),
                                           width: drawWidth, height: height), withAttributes: attributes)
    }

    override func updateLayer() {
        layer?.cornerRadius = OrbitTokens.Radius.quickWindowAddress
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.095).cgColor
    }
}

extension OrbitTokens.Metrics.QuickWindow {
    static let openInCornerRadius: CGFloat = 7
}

@MainActor
final class BrowserQuickWindowToolbarView: NSView {
    let fill = OrbitThemeFillView(frame: .zero)
    weak var addressField: BrowserQuickWindowAddressField?
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(fill)
        let frost = OrbitFloatingMaterial.install(in: self, radius: 0)
        addSubview(frost, positioned: .above, relativeTo: fill)
    }
    required init?(coder: NSCoder) { nil }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func layout() {
        super.layout()
        fill.windowFillSize = window?.contentView?.bounds.size
        fill.frame = bounds
        if let addressField {
            window?.invalidateCursorRects(for: addressField)
            addressField.needsDisplay = true
        }
    }
}

@MainActor
final class BrowserQuickWindowOpenGroup: NSView {
    var accent = OrbitTokens.ThemeAccent.defaultSpace { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { true }
    override func layout() { super.layout(); updateLayer() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateLayer() }
    override func updateLayer() {
        layer?.masksToBounds = true
        layer?.cornerRadius = OrbitTokens.Metrics.QuickWindow.openInCornerRadius
        layer?.backgroundColor = NSColor(srgbRed: 8 / 255, green: 10 / 255, blue: 22 / 255, alpha: 0.58).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
    }
}

/// Bound each toolbar arrow to its control, including disabled controls, with subtle hover feedback.
@MainActor
class BrowserQuickWindowButton: NSButton {
    var arrowCursorRect: NSRect { bounds.intersection(visibleRect) }
    var normalFillColor: NSColor? { didSet { updateAppearanceState() } }
    var hoverFillColor: NSColor? { didSet { updateAppearanceState() } }
    var normalTintColor: NSColor? { didSet { updateAppearanceState() } }
    var hoverTintColor: NSColor? { didSet { updateAppearanceState() } }
    var hoverCornerRadius: CGFloat = 5 { didSet { updateAppearanceState() } }
    private(set) var isHovered = false
    private var hoverArea: NSTrackingArea?
    override var isEnabled: Bool {
        didSet { if isEnabled != oldValue { updateAppearanceState() } }
    }

    override func resetCursorRects() { addCursorRect(arrowCursorRect, cursor: .arrow) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        updateAppearanceState()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        updateAppearanceState()
    }

    func updateAppearanceState() {
        let activeHover = isHovered && isEnabled
        if normalFillColor != nil || hoverFillColor != nil {
            wantsLayer = true
            layer?.cornerRadius = hoverCornerRadius
            layer?.backgroundColor = (activeHover ? (hoverFillColor ?? normalFillColor) : normalFillColor)?.cgColor
        }
        if let tint = activeHover ? (hoverTintColor ?? normalTintColor) : normalTintColor {
            contentTintColor = tint
        }
        needsDisplay = true
    }
}

/// A two-tone promotion CTA, compact keyboard hint, and disclosure separator painted without intercepting hits.
@MainActor
final class BrowserQuickWindowOpenButton: BrowserQuickWindowButton {
    var destinationName = "" { didSet { needsDisplay = true } }
    var shortcut = "" { didSet { needsDisplay = true } }

    private static let leadingPadding: CGFloat = 10
    private static let trailingBeforeDivider: CGFloat = 9
    private static let labelToBadgeGap: CGFloat = 7
    private static let badgeHorizontalPadding: CGFloat = 5
    private static let badgeHeight: CGFloat = 19
    private static let dividerWidth: CGFloat = 1

    private func attributedTitle(color: NSColor) -> NSAttributedString {
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        let baseFont = font ?? BrandTextStyle.ui.font(size: 13, weight: .medium)
        let emphasisFont = BrandTextStyle.ui.font(size: baseFont.pointSize, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let result = NSMutableAttributedString(string: title, attributes: [
            .font: baseFont,
            .foregroundColor: color.withAlphaComponent(0.56 * alpha),
            .paragraphStyle: paragraph
        ])
        if !destinationName.isEmpty, let range = (title as NSString).range(of: destinationName, options: .backwards).toValidRange() {
            result.addAttributes([
                .font: emphasisFont,
                .foregroundColor: color.withAlphaComponent(0.94 * alpha)
            ], range: range)
        } else {
            result.addAttributes([
                .foregroundColor: color.withAlphaComponent(0.92 * alpha)
            ], range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    private func shortcutHint(color: NSColor) -> (attributed: NSAttributedString, badgeWidth: CGFloat)? {
        guard !shortcut.isEmpty else { return nil }
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        let attributed = NSAttributedString(string: shortcut, attributes: [
            .font: BrandTextStyle.ui.font(size: 11, weight: .semibold),
            .foregroundColor: color.withAlphaComponent(0.58 * alpha)
        ])
        let badgeWidth = max(24, ceil(attributed.size().width) + Self.badgeHorizontalPadding * 2)
        return (attributed, badgeWidth)
    }

    func preferredWidth() -> CGFloat {
        let color = contentTintColor ?? NSColor.white
        let labelWidth = ceil(attributedTitle(color: color).size().width)
        let badgeAllowance: CGFloat
        if let hint = shortcutHint(color: color) {
            badgeAllowance = Self.labelToBadgeGap + hint.badgeWidth
        } else {
            badgeAllowance = 0
        }
        return Self.leadingPadding + labelWidth + badgeAllowance + Self.trailingBeforeDivider + Self.dividerWidth
    }

    override func draw(_ dirtyRect: NSRect) {
        let color = contentTintColor ?? NSColor.white
        if isHovered && isEnabled {
            NSColor.white.withAlphaComponent(0.06).setFill()
            NSRect(x: 0, y: 0, width: max(0, bounds.width - Self.dividerWidth), height: bounds.height).fill()
        }
        let hint = shortcutHint(color: color)
        let badgeTotalWidth = hint.map { Self.labelToBadgeGap + $0.badgeWidth } ?? 0
        let text = attributedTitle(color: color)
        let textHeight = ceil(text.size().height)
        let maxTextWidth = max(0, bounds.width - Self.leadingPadding - badgeTotalWidth - Self.trailingBeforeDivider - Self.dividerWidth)
        text.draw(in: NSRect(x: Self.leadingPadding, y: floor((bounds.height - textHeight) / 2),
                             width: maxTextWidth, height: textHeight))
        if let hint {
            let rect = NSRect(x: bounds.maxX - Self.dividerWidth - Self.trailingBeforeDivider - hint.badgeWidth,
                              y: floor((bounds.height - Self.badgeHeight) / 2),
                              width: hint.badgeWidth, height: Self.badgeHeight)
            NSColor.white.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let hintSize = hint.attributed.size()
            hint.attributed.draw(at: NSPoint(x: rect.midX - hintSize.width / 2,
                                             y: rect.midY - hintSize.height / 2))
        }
        let dividerHeight: CGFloat = 16
        NSColor.white.withAlphaComponent(0.14).setFill()
        NSRect(x: bounds.maxX - Self.dividerWidth, y: floor((bounds.height - dividerHeight) / 2),
               width: Self.dividerWidth, height: dividerHeight).fill()
    }
}

private extension NSRange {
    func toValidRange() -> NSRange? { location == NSNotFound ? nil : self }
}
