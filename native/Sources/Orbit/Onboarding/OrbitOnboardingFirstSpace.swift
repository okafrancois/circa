import BrowserCore
import BrowserShell

/// The identity promised by the first-Space preview, persisted before the browser opens.
@MainActor
enum OrbitOnboardingFirstSpace {
    static var name: String { uiText("Personal") }

    /// Keep the native appearance on fresh installs without recolouring existing Spaces.
    static let neutral = BrowserSpaceTheme(
        presetID: "circa.neutral", mode: .automatic, colors: [], intensity: BrowserSpaceTheme.defaultIntensity, noise: 0,
        light: .init(stops: [.init(hex: 0xEAEAE9)]),
        dark: .init(stops: [.init(hex: 0x282828)]))

    static func planet(for theme: BrowserSpaceTheme?) -> BrowserSpacePlanet? {
        guard let index = BrandPalette.spaceGradients.firstIndex(where: { "brand." + $0.id == theme?.presetID }) else { return nil }
        return BrowserSpacePlanet.selectable[index]
    }

    static func apply(_ theme: BrowserSpaceTheme?, spaceID: SpaceID, profileID: ProfileID,
                      store: BrowserStore, settings: BrowserSettingsStore) async throws {
        try theme?.validate()
        guard await store.catalogSnapshot().spaces.first(where: { $0.id == spaceID })?.profileID == profileID else {
            throw BrowserSpaceThemeError.conflict
        }
        try await store.renameSpace(spaceID, name: name)
        if let planet = planet(for: theme) {
            try await settings.updateSpace(spaceID) { $0.iconSelection = .planet(planet) }
        }
        try await store.setSpaceTheme(theme, for: spaceID, profileID: profileID)
    }
}
