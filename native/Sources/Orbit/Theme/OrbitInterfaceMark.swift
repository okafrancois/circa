import AppKit
import BrowserShell

/// The welcome mark keeps the sun in colour. Small interface marks inherit their local ink.
@MainActor
enum OrbitInterfaceMark {
    private static let light = load("sign-color")
    private static let dark = load("welcome-dark")
    static let template: NSImage? = {
        let image = load("interface-mark")
        image?.isTemplate = true
        return image
    }()

    static func welcome(for appearance: NSAppearance) -> NSImage? {
        welcome(for: OrbitAppearance.isDark(appearance) ? NSAppearance.Name.darkAqua : .aqua)
    }

    static func welcome(for name: NSAppearance.Name) -> NSImage? {
        name == .darkAqua ? dark : light
    }

    static func load(_ name: String) -> NSImage? {
        BrowserText.secondaryBrandResource(name, extension: "pdf").flatMap(NSImage.init(contentsOf:))
    }
}
