import Foundation

/// Product constants the `circa` command needs without linking the browser core.
public enum CLIControlDefaults {
    /// Name of the browser's folder under Application Support; must equal
    /// `ProductIdentity.dataDirectoryName` (checked by `CLIControlProtocolTests`).
    public static let dataDirectoryName = "Orbit"
}
