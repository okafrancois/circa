import AppKit
import BrowserEngine

extension BrowserWindowController {
    /// The command-line control indicator of this window, if one is installed.
    var cliControlIndicator: CLIControlIndicatorView? {
        contentCard.subviews.lazy.compactMap { $0 as? CLIControlIndicatorView }.first
    }

    /// Shows `state` as a pill over the page. Private windows never get one.
    @discardableResult
    func installCLIControlIndicator(_ state: CLIControlActivityState) -> CLIControlIndicatorView? {
        guard !isPrivateWindow else { return nil }
        let indicator: CLIControlIndicatorView
        if let existing = cliControlIndicator, existing.state === state {
            indicator = existing
        } else {
            cliControlIndicator?.removeFromSuperview()
            indicator = CLIControlIndicatorView(state: state)
        }
        // Page surfaces are added over time; keep the pill above them.
        indicator.attach(to: contentCard)
        return indicator
    }
}
