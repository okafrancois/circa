import AppKit
import BrowserCore

/// Stable and Nightly share one acknowledgement, even when both builds are installed.
@MainActor
final class FinalReleaseNotice: NSObject {
    private static let key = "CircaFinalReleaseAcknowledged"
    private let defaults: UserDefaults
    private var presenting = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func admitted(info: [String: Any], arguments: [String], synthetic: Bool) -> Bool {
        guard !arguments.contains("--ephemeral"), !arguments.contains("--session-file") else { return false }
        if synthetic { return arguments.contains("--show-final-notice") }
        return info["CFBundleIdentifier"] as? String == ProductIdentity.bundleIdentifier
            && OrbitReleaseNotes.runningVersionURL(info: info) != nil
    }

    var acknowledged: Bool { defaults.bool(forKey: Self.key) }

    func start() {
        guard !acknowledged, Self.admitted(info: Bundle.main.infoDictionary ?? [:],
            arguments: CommandLine.arguments, synthetic: activeSyntheticDataGuard() != nil) else { return }
        // Restoration, onboarding and external launches can make a regular window key later.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didEndSheetNotification,
                     NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name, object: nil)
        }
    }

    @objc private func windowChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, !presenting, !acknowledged, NSApp.isActive,
                  let window = NSApp.keyWindow, window.isVisible, window.attachedSheet == nil,
                  let owner = window.windowController as? OrbitWindowController,
                  !owner.isPrivateWindow, owner.session.snapshot?.isStandalone == false,
                  owner.acceptsCommands else { return }
            presenting = true
            let alert = Self.alert()
            alert.beginSheetModal(for: window) { [weak self, weak owner] response in
                guard let self else { return }
                presenting = false
                guard let url = acknowledge(response), let owner else { return }
                if owner.palette.isPresented { owner.palette.dismiss(returnFocus: false) }
                owner.openTab(url: url)
            }
        }
    }

    func acknowledge(_ response: NSApplication.ModalResponse) -> URL? {
        let url: URL?
        switch response {
        case .alertFirstButtonReturn: url = nil
        case .alertSecondButtonReturn: url = URL(string: "https://crabrowser.app/")
        case .alertThirdButtonReturn: url = URL(string: "https://ardia.dev/")
        default: return nil
        }
        defaults.set(true, forKey: Self.key)
        NotificationCenter.default.removeObserver(self)
        return url
    }

    static func alert() -> OrbitFrostAlert {
        let alert = OrbitFloatingMaterial.alert()
        alert.messageText = uiText("Thank you for using Circa")
        alert.informativeText = [
            uiText("This is the last version of Circa. I’m ending maintenance, including security updates. Please switch to a maintained browser."),
            uiText("I’ll be contributing to two open-source projects I recommend so we can build them together."),
            uiText("Choose Cra for familiar Spaces, pinned tabs and split views."),
            uiText("Choose Ardia for a flexible sidebar and Chromium with Helium’s privacy protections.")
        ].joined(separator: "\n\n")
        alert.addButton(withTitle: uiText("Close"))
        alert.addButton(withTitle: uiText("Visit Cra"))
        alert.addButton(withTitle: uiText("Visit Ardia"))
        return alert
    }
}
