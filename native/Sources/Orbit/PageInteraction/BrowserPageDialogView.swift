import AppKit
import BrowserShell

/// What a tab-modal page dialog shows (CH-ESSENTIALS). Kind identifies the request for tests and
/// the smoke; text is already localized.
struct BrowserPageDialogSpec: Equatable {
    enum Kind: String, Equatable {
        case alert, confirm, prompt, beforeUnload, authentication, externalProtocol, folderUpload, unresponsive
    }

    struct Field: Equatable {
        var label: String
        var initialValue: String = ""
        var isSecure = false
    }

    var kind: Kind
    var title: String
    var message: String?
    /// A secondary line, for example the insecure-connection warning of an HTTP sign-in.
    var note: String?
    var fields: [Field] = []
    var checkbox: String?
    var primary: String
    var secondary: String?
    /// Escape chooses the primary button (Wait in the unresponsive dialog) instead of the secondary.
    var escapeChoosesPrimary = false
}

struct BrowserPageDialogResult: Equatable {
    var accepted: Bool
    var fieldValues: [String] = []
    var checkboxChecked = false
}

/// A dialog over one document only, the way Chromium shows tab-modal dialogs: a card at the top
/// center of the page over a light scrim that takes the page's mouse events. It is a subview of the
/// surface's host view, so it follows its tab (hidden with it, shown again with it), its Split pane,
/// its Peek and its Little Circa window, and never covers another document.
@MainActor
final class BrowserPageDialogView: NSView {
    let spec: BrowserPageDialogSpec
    private let card = NSView()
    private var inputs: [NSTextField] = []
    private var checkbox: NSButton?
    private let completion: (BrowserPageDialogResult) -> Void
    private var isFinished = false

    init(spec: BrowserPageDialogSpec, completion: @escaping (BrowserPageDialogResult) -> Void) {
        self.spec = spec
        self.completion = completion
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.12).cgColor
        build()
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCardColors()
    }

    private func updateCardColors() {
        card.layer?.backgroundColor = NSColor.windowBackgroundColor.resolvedCGColor(for: effectiveAppearance)
        card.layer?.borderColor = NSColor.separatorColor.resolvedCGColor(for: effectiveAppearance)
    }

    // The page under the scrim receives no pointer events while the dialog is up.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override var acceptsFirstResponder: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        claimFocus()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        claimFocus()
    }

    /// The first field, or the default button, takes the focus while the dialog's page is shown in
    /// the key window.
    func claimFocus() {
        guard let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor else { return }
        if let field = inputs.first { window.makeFirstResponder(field) }
        else { window.makeFirstResponder(nil) }
    }

    private func build() {
        card.wantsLayer = true
        card.layer?.cornerRadius = 12
        // A dialog opened in the current appearance may never receive a change callback.
        updateCardColors()
        card.layer?.borderWidth = 0.5
        card.shadow = {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 18
            shadow.shadowOffset = NSSize(width: 0, height: -4)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
            return shadow
        }()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilitySubrole(.dialog)
        card.setAccessibilityLabel(spec.title)
        addSubview(card)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        let title = NSTextField(wrappingLabelWithString: spec.title)
        title.font = BrandTextStyle.ui.font(size: 13, weight: .semibold)
        title.isSelectable = false
        stack.addArrangedSubview(title)
        title.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if let message = spec.message, !message.isEmpty {
            let label = NSTextField(wrappingLabelWithString: Self.displayed(message))
            label.font = BrandTextStyle.ui.font(size: 13)
            label.isSelectable = true
            label.maximumNumberOfLines = 24
            stack.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if let note = spec.note {
            let label = NSTextField(wrappingLabelWithString: note)
            label.font = BrandTextStyle.ui.font(size: 11)
            label.textColor = .secondaryLabelColor
            stack.addArrangedSubview(label)
        }
        for field in spec.fields {
            let input: NSTextField = field.isSecure ? NSSecureTextField() : NSTextField()
            input.font = BrandTextStyle.body.font(size: 13)
            input.placeholderString = field.label
            input.stringValue = field.initialValue
            input.setAccessibilityLabel(field.label)
            input.target = self
            input.action = #selector(acceptAction(_:))
            inputs.append(input)
            stack.addArrangedSubview(input)
            input.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if let text = spec.checkbox {
            let box = NSButton(checkboxWithTitle: text, target: nil, action: nil)
            box.font = BrandTextStyle.ui.font(size: 13)
            checkbox = box
            stack.addArrangedSubview(box)
        }

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        buttons.addArrangedSubview(spacer)
        if let secondary = spec.secondary {
            let button = NSButton(title: secondary, target: self, action: #selector(cancelAction(_:)))
            button.font = BrandTextStyle.ui.font(size: 13)
            button.bezelStyle = .rounded
            if !spec.escapeChoosesPrimary { button.keyEquivalent = "\u{1b}" }
            buttons.addArrangedSubview(button)
        }
        let primary = NSButton(title: spec.primary, target: self, action: #selector(acceptAction(_:)))
        primary.font = BrandTextStyle.ui.font(size: 13)
        primary.bezelStyle = .rounded
        primary.keyEquivalent = "\r"
        buttons.addArrangedSubview(primary)
        if spec.secondary == nil || spec.escapeChoosesPrimary {
            // Escape also dismisses an alert (OK) and keeps waiting in the unresponsive dialog.
            let escape = NSButton(title: "", target: self, action: #selector(escapeAction(_:)))
            escape.keyEquivalent = "\u{1b}"
            escape.isBordered = false
            escape.setAccessibilityElement(false)
            escape.frame = .zero
            buttons.addArrangedSubview(escape)
            escape.widthAnchor.constraint(equalToConstant: 0).isActive = true
        }
        stack.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            card.widthAnchor.constraint(equalToConstant: 420).withPriority(.defaultHigh),
            card.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24),
            card.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])
    }

    /// Very long page messages are cut, as Chromium elides them; never a trap for the window.
    static func displayed(_ message: String) -> String {
        let limit = 3000
        guard message.count > limit else { return message }
        return String(message.prefix(limit)) + "…"
    }

    @objc private func acceptAction(_ sender: Any?) { finish(accepted: true) }
    @objc private func cancelAction(_ sender: Any?) { finish(accepted: false) }
    @objc private func escapeAction(_ sender: Any?) { finish(accepted: spec.escapeChoosesPrimary || spec.secondary == nil) }

    /// Answers once (button, keyboard, test or smoke), then leaves the page.
    func finish(accepted: Bool, fieldValues: [String]? = nil, checkboxChecked: Bool? = nil) {
        guard !isFinished else { return }
        isFinished = true
        let values = fieldValues ?? inputs.map(\.stringValue)
        let checked = checkboxChecked ?? (checkbox?.state == .on)
        removeFromSuperview()
        completion(BrowserPageDialogResult(accepted: accepted, fieldValues: values, checkboxChecked: checked))
    }
}

/// Shown in place of a document whose renderer ended (Chromium's sad tab is Views and crashes in
/// hosted mode): Chromium's wording, with Reload. Removed by the next committed document.
@MainActor
final class BrowserPageCrashedView: NSView {
    private let reload: () -> Void
    private let closePage: (() -> Void)?

    init(termination: String, close: (() -> Void)? = nil, reload: @escaping () -> Void) {
        self.reload = reload
        closePage = close
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = BrandPalette.pageWhite.cgColor
        let icon = NSImageView(image: BrowserText.secondaryBrandResource("page-crashed", extension: "png").flatMap { NSImage(contentsOf: $0) } ?? NSImage())
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(wrappingLabelWithString: uiText("This tab drifted off."))
        title.attributedStringValue = BrandTextStyle.title.attributedString(title.stringValue, size: 25, attributes: [.foregroundColor: BrandPalette.ink])
        let message = NSTextField(wrappingLabelWithString: uiText("It stopped responding. Nothing else was affected."))
        message.font = BrandTextStyle.body.font(size: 12)
        message.textColor = BrandPalette.ink2
        let button = OrbitNativePrintButton(title: uiText("Reload"), target: self, action: #selector(reloadAction(_:)))
        button.keyEquivalent = "\r"
        var actions: [NSView] = [button]
        if close != nil {
            let closeButton = NSButton(title: uiText("Close tab"), target: self, action: #selector(closeAction(_:)))
            closeButton.isBordered = false
            closeButton.attributedTitle = NSAttributedString(string: closeButton.title, attributes: [
                .font: BrandFonts.ui(11, weight: .semibold), .foregroundColor: BrandPalette.ink,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ])
            actions.append(closeButton)
        }
        let row = NSStackView(views: actions); row.spacing = 12
        let stack = NSStackView(views: [icon, title, message, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 560),
            icon.widthAnchor.constraint(equalToConstant: 132),
            icon.heightAnchor.constraint(equalToConstant: 67)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(uiText("This tab drifted off."))
        identifier = NSUserInterfaceItemIdentifier("orbit.page-crashed.\(termination)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }
    override func mouseDown(with event: NSEvent) {}

    @objc private func reloadAction(_ sender: Any?) { reload() }
    func performReload() { reload() }
    @objc private func closeAction(_ sender: Any?) { closePage?() }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
