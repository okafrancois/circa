import AppKit
import BrowserShell
import Combine

/// The top-center pill shown on non-private windows while a command-line client changes the
/// browser. It only takes clicks on itself; the page around it stays interactive.
@MainActor
final class CLIControlIndicatorView: NSView {
    static let identifier = "cli-control-indicator-pill"
    static let stopButtonIdentifier = "cli-control-stop-button"

    let state: CLIControlActivityState
    let label = NSTextField(labelWithString: "")
    let stopButton = NSButton(title: uiText("Stop"), target: nil, action: nil)
    private var observation: AnyCancellable?

    init(state: CLIControlActivityState) {
        self.state = state
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        OrbitFloatingMaterial.install(in: self, radius: 15)
        label.font = BrandTextStyle.ui.font(size: 12, weight: .medium)
        label.textColor = OrbitFloatingMaterial.body
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stopButton.bezelStyle = .push
        stopButton.controlSize = .small
        stopButton.font = BrandTextStyle.ui.font(size: 11, weight: .medium)
        stopButton.target = self
        stopButton.action = #selector(stop)
        stopButton.setAccessibilityIdentifier(Self.stopButtonIdentifier)
        stopButton.setAccessibilityLabel(uiText("Stop command-line control"))
        let row = NSStackView(views: [label, stopButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 4)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 30),
            widthAnchor.constraint(lessThanOrEqualToConstant: 420),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier(Self.identifier)
        observation = state.$isVisible.combineLatest(state.$callerName)
            .sink { [weak self] visible, caller in
                MainActor.assumeIsolated { self?.render(visible: visible, caller: caller) }
            }
    }
    required init?(coder: NSCoder) { nil }

    static func title(for caller: String?) -> String {
        guard let caller, !caller.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return uiText("Controlled from the command line")
        }
        return uiFormat("Controlled by %@", caller)
    }

    private func render(visible: Bool, caller: String?) {
        let title = Self.title(for: caller)
        label.stringValue = title
        setAccessibilityLabel(title)
        isHidden = !visible
    }

    /// Pins the pill to the top center of `container`, above every other subview.
    func attach(to container: NSView) {
        if superview === container, container.subviews.last === self { return }
        removeFromSuperview()
        container.addSubview(self, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: container.centerXAnchor),
            topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 12),
        ])
    }

    @objc private func stop() { state.stopRequested() }
}
