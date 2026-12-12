import BrowserCore

extension CLIControlRouter {
    static let catalog = CLIControlCatalog.catalog

    static func raisesIndicator(_ method: String) -> Bool {
        CLIControlCatalog.byName[method]?.raisesIndicator == true
    }
}
