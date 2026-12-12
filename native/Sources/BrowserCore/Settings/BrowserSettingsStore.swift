import Foundation

public enum BrowserReducedMotionSetting: String, Codable, CaseIterable, Sendable {
    case system, reduce, full
    public var override: Bool? {
        switch self { case .system: nil; case .reduce: true; case .full: false }
    }
}

public enum BrowserMemorySaverSetting: String, Codable, CaseIterable, Sendable {
    case fiveMinutes, fifteenMinutes, thirtyMinutes, oneHour, twoHours, fourHours, sixHours, never
    public var interval: TimeInterval? {
        switch self {
        case .fiveMinutes: 300
        case .fifteenMinutes: 900
        case .thirtyMinutes: 1800
        case .oneHour: 3600
        case .twoHours: 7200
        case .fourHours: 14400
        case .sixHours: 21600
        case .never: nil
        }
    }
}

public enum BrowserCalendarReminderTime: String, Codable, CaseIterable, Sendable {
    case twoMinutes, fiveMinutes, tenMinutes, never
    public var interval: TimeInterval? {
        switch self { case .twoMinutes: 120; case .fiveMinutes: 300; case .tenMinutes: 600; case .never: nil }
    }
}

public struct BrowserProfileSettings: Codable, Equatable, Sendable {
    public var searchEngine: SearchEngine = .google
    public var showSearchSuggestions = true
    public var opensPinnedLinksInPeek = true
    public var shiftClickOpensPeek = true
    public var extensionPinOrder: [String] = []
    public var disabledLiveCalendars: Set<TabID> = []
    public var hiddenCalendarPreviews: Set<TabID> = []
    public var hiddenCalendarMeetingLinks: Set<TabID> = []
    public var calendarReminderTimes: [TabID: BrowserCalendarReminderTime] = [:]
    public func calendarReminderTime(for tab: TabID) -> BrowserCalendarReminderTime {
        hiddenCalendarMeetingLinks.contains(tab) ? .never : calendarReminderTimes[tab] ?? .fiveMinutes
    }
    public var hiddenCalendarCountdowns: Set<TabID> = []
    public var hiddenGmailBadges: Set<TabID> = []
    /// Built-in ad and tracker blocking, on by default.
    public var blocksAdsAndTrackers = true
    public init() {}
    private enum CodingKeys: String, CodingKey {
        case disabledLiveCalendars, hiddenCalendarPreviews, hiddenCalendarCountdowns, hiddenCalendarMeetingLinks, calendarReminderTimes
        case showSearchSuggestions, searchEngine, opensPinnedLinksInPeek, shiftClickOpensPeek, extensionPinOrder, hiddenGmailBadges, blocksAdsAndTrackers
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        searchEngine = try values.decode(SearchEngine.self, forKey: .searchEngine)
        showSearchSuggestions = try values.decodeIfPresent(Bool.self, forKey: .showSearchSuggestions) ?? true
        opensPinnedLinksInPeek = try values.decode(Bool.self, forKey: .opensPinnedLinksInPeek)
        shiftClickOpensPeek = try values.decode(Bool.self, forKey: .shiftClickOpensPeek)
        extensionPinOrder = (try? values.decode([String].self, forKey: .extensionPinOrder)) ?? []
        disabledLiveCalendars = try values.decodeIfPresent(Set<TabID>.self, forKey: .disabledLiveCalendars) ?? []
        hiddenCalendarPreviews = try values.decodeIfPresent(Set<TabID>.self, forKey: .hiddenCalendarPreviews) ?? []
        hiddenCalendarMeetingLinks = try values.decodeIfPresent(Set<TabID>.self, forKey: .hiddenCalendarMeetingLinks) ?? []
        calendarReminderTimes = try values.decodeIfPresent([TabID: BrowserCalendarReminderTime].self, forKey: .calendarReminderTimes) ?? [:]
        hiddenCalendarCountdowns = try values.decodeIfPresent(Set<TabID>.self, forKey: .hiddenCalendarCountdowns) ?? []
        hiddenGmailBadges = try values.decodeIfPresent(Set<TabID>.self, forKey: .hiddenGmailBadges) ?? []
        blocksAdsAndTrackers = try values.decodeIfPresent(Bool.self, forKey: .blocksAdsAndTrackers) ?? true
    }
}

/// Named palettes use the existing THEME resolver; arbitrary colours are not inferred from Orbit.
public enum BrowserSpacePalette: String, Codable, CaseIterable, Sendable {
    case automatic, amberCoral, lavender, rosePlum, limeCitrus
}

/// Stable artwork identifiers; automatic follows the Space's default tint.
public enum BrowserSpacePlanet: String, Codable, CaseIterable, Sendable {
    case automatic, work, home, reading, sideProject, sky, night
    public static let selectable: [Self] = [.work, .home, .reading, .sideProject, .sky, .night]
    public func index(defaultIndex: Int = 0) -> Int {
        switch self {
        case .automatic: ((defaultIndex % 4) + 4) % 4
        case .work: 0
        case .home: 1
        case .reading: 2
        case .sideProject: 3
        case .sky: 4
        case .night: 5
        }
    }
    public static func closest(to symbol: String) -> Self {
        let words = symbol.split(separator: ".").map(String.init)
        if words.contains(where: { ["house", "home", "bed", "building"].contains($0) }) { return .home }
        if words.contains(where: { ["book", "books", "text", "doc", "newspaper", "bookmark"].contains($0) }) { return .reading }
        if words.contains(where: { ["heart", "paintbrush", "sparkles", "star", "pencil", "gamecontroller"].contains($0) }) { return .sideProject }
        return .work
    }
}

/// A Space has one icon choice. Native symbols remain a compatibility value and a tab icon kind.
public enum BrowserSpaceIcon: Codable, Equatable, Hashable, Sendable {
    case none
    case grapheme(String)
    case systemSymbol(String)
    case planet(BrowserSpacePlanet)

    public var isValid: Bool {
        switch self {
        case .none, .planet: true
        case .grapheme(let value): !value.isEmpty && BrowserSpaceSettings.isValidIcon(value)
        case .systemSymbol(let name): Self.isValidSymbolIdentifier(name)
        }
    }

    /// Bounded ASCII components. Availability on this OS is checked by the native picker.
    public static func isValidSymbolIdentifier(_ name: String) -> Bool {
        guard (1...96).contains(name.utf8.count), let first = name.utf8.first,
              (97...122).contains(first) else { return false }
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) }
        }
    }

    public init(legacyIcon: String) { self = legacyIcon.isEmpty ? .none : .grapheme(legacyIcon) }
}

public struct BrowserSpaceSettings: Codable, Equatable, Sendable {
    private var grapheme = ""
    private var systemSymbol: String?
    private var planet: BrowserSpacePlanet?
    private var invalidIconSelection: BrowserSpaceIcon?
    /// Compatibility field edits replace the whole choice, including when clearing an emoji.
    public var icon: String {
        get { grapheme }
        set { grapheme = newValue; systemSymbol = nil; planet = nil; invalidIconSelection = nil }
    }
    public var iconSelection: BrowserSpaceIcon {
        get { invalidIconSelection ?? planet.map(BrowserSpaceIcon.planet) ?? systemSymbol.map(BrowserSpaceIcon.systemSymbol) ?? BrowserSpaceIcon(legacyIcon: grapheme) }
        set {
            invalidIconSelection = newValue.isValid ? nil : newValue
            switch newValue {
            case .none: grapheme = ""; systemSymbol = nil; planet = nil
            case .grapheme(let value): grapheme = value; systemSymbol = nil; planet = nil
            case .systemSymbol(let name): grapheme = ""; systemSymbol = name; planet = nil
            case .planet(let value): grapheme = ""; systemSymbol = nil; planet = value
            }
        }
    }
    public var palette: BrowserSpacePalette = .automatic
    public init() {}
    private enum CodingKeys: String, CodingKey { case icon, systemSymbol, planet, palette }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        planet = nil // An explicitly saved legacy empty icon means dots, never a default planet.
        grapheme = try values.decode(String.self, forKey: .icon)
        palette = try values.decode(BrowserSpacePalette.self, forKey: .palette)
        // Optional future/malformed metadata must not quarantine otherwise usable preferences.
        // Recognized symbols retain their identity; load never writes the source file.
        if let name = try? values.decode(String.self, forKey: .systemSymbol),
           BrowserSpaceIcon.isValidSymbolIdentifier(name) {
            systemSymbol = name
            grapheme = ""
        }
        if let value = try? values.decode(BrowserSpacePlanet.self, forKey: .planet) {
            planet = value; grapheme = ""; systemSymbol = nil
        }
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(grapheme, forKey: .icon)
        try values.encodeIfPresent(systemSymbol, forKey: .systemSymbol)
        try values.encodeIfPresent(planet, forKey: .planet)
        try values.encode(palette, forKey: .palette)
    }
    public static func isValidIcon(_ icon: String) -> Bool {
        icon.count <= 1 && icon.unicodeScalars.allSatisfy {
            $0.value >= 0x20 && !(0x7f...0x9f).contains($0.value) && $0.value != 0x2028 && $0.value != 0x2029
        }
    }
}

public struct BrowserInteractionPreferences: Codable, Equatable, Sendable {
    public var warnBeforeQuitting = true
    public var playSoundEffects = true
    public var meetingReminderSound = true
    public var hapticFeedback = true
    /// View > Show/Hide Toolbar: an always-visible toolbar above the page.
    public var showsToolbar = false
    public var toolbarShowsFullURL = true
    public var sidebarOnRight = false
    public init() {}
    private enum CodingKeys: String, CodingKey { case warnBeforeQuitting, playSoundEffects, meetingReminderSound, hapticFeedback, showsToolbar, toolbarShowsFullURL, sidebarOnRight }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        warnBeforeQuitting = try values.decodeIfPresent(Bool.self, forKey: .warnBeforeQuitting) ?? true
        playSoundEffects = try values.decodeIfPresent(Bool.self, forKey: .playSoundEffects) ?? true
        meetingReminderSound = try values.decodeIfPresent(Bool.self, forKey: .meetingReminderSound) ?? true
        hapticFeedback = try values.decodeIfPresent(Bool.self, forKey: .hapticFeedback) ?? true
        showsToolbar = try values.decodeIfPresent(Bool.self, forKey: .showsToolbar) ?? false
        toolbarShowsFullURL = try values.decodeIfPresent(Bool.self, forKey: .toolbarShowsFullURL) ?? true
        sidebarOnRight = try values.decodeIfPresent(Bool.self, forKey: .sidebarOnRight) ?? false
    }
}

/// Device-local download choices shared by normal and private windows.
public struct BrowserDownloadPreferences: Codable, Equatable, Sendable {
    public var folderPath: String?
    public var asksWhereToSave = false
    public init() {}
    public var folderURL: URL {
        folderPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }
}

public struct BrowserSettingsDocument: Codable, Equatable, Sendable {
    public static let currentVersion = 2
    public var version = Self.currentVersion
    public var reducedMotion: BrowserReducedMotionSetting = .system
    public var interaction = BrowserInteractionPreferences()
    public var downloads = BrowserDownloadPreferences()
    public var siteSearches: [BrowserSiteSearch] = BrowserSiteSearch.builtIns
    public var memorySaver: BrowserMemorySaverSetting = .oneHour
    public var safeBrowsingEnabled = false
    /// Off by default: web pages follow the standard scrollbar behavior unless the user opts in. Read once
    /// at launch, because the engine fixes its scrollbar mode at startup.
    public var overlayScrollbars = false
    public var allowJavaScriptFromAppleEvents = false
    /// Off by default: local tools using the `circa` command can control open non-private tabs only
    /// after the user opts in. Device-local, like the Apple Events JavaScript switch.
    public var allowCommandLineControl = false
    public var automaticPictureInPicture = true
    /// Device-local opt-in for cached sidebar tab hover cards.
    public var showsTabHoverPreviews = false
    /// Pages fill the window edge to edge unless the user keeps the spaced layout.
    public var showsSpaceAroundPages = false
    public var quickWindowArchiveThreshold: BrowserAutoArchiveThreshold = .sixHours
    /// Device-local domain/account choices, excluded from the sync projection.
    public var quickWindowProfilesByDomain: [String: ProfileID] = [:]
    public var enablesBoostsOnWebsites = true
    public var hasSeenBoostsIntroduction = false
    /// Device-local presentation preference: Space indicators draw dots instead of the chosen
    /// icons. Stored per-Space icon choices are never modified by this preference.
    public var usesDotsForSpaceIcons = false
    public var opensExternalLinksInQuickWindow = true {
        didSet {
            // Keep the legacy preference and ATC's destination consistent before encoding.
            if opensExternalLinksInQuickWindow != (linkRouting.defaultDestination == .quickWindow) {
                linkRouting.defaultDestination = opensExternalLinksInQuickWindow ? .quickWindow : .mostRecentSpace
            }
        }
    }
    public var linkRouting = BrowserLinkRouting() {
        didSet { opensExternalLinksInQuickWindow = linkRouting.defaultDestination == .quickWindow }
    }
    public var lastActiveWindowID: WindowID?
    public var lastActiveSpaceID: SpaceID?
    /// Device-local, excluded from the sync projection: AI programs are installed per Mac.
    public var ai = BrowserAIPreferences()
    public var profiles: [ProfileID: BrowserProfileSettings] = [:]
    public var spaces: [SpaceID: BrowserSpaceSettings] = [:]
    public init() {}
    private enum CodingKeys: String, CodingKey {
        case ai, allowJavaScriptFromAppleEvents, siteSearches, safeBrowsingEnabled, overlayScrollbars, quickWindowArchiveThreshold, quickWindowProfilesByDomain, downloads, automaticPictureInPicture, showsSpaceAroundPages, hasSeenBoostsIntroduction, enablesBoostsOnWebsites, interaction, memorySaver, linkRouting, version, reducedMotion, profiles, spaces, opensExternalLinksInQuickWindow, lastActiveWindowID, lastActiveSpaceID
        case usesDotsForSpaceIcons, showsTabHoverPreviews, allowCommandLineControl
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Retired secondary appearance fields are ignored and omitted on the next save.
        version = try values.decode(Int.self, forKey: .version)
        reducedMotion = try values.decode(BrowserReducedMotionSetting.self, forKey: .reducedMotion)
        interaction = try values.decodeIfPresent(BrowserInteractionPreferences.self, forKey: .interaction) ?? .init()
        siteSearches = try values.decodeIfPresent([BrowserSiteSearch].self, forKey: .siteSearches) ?? BrowserSiteSearch.builtIns
        downloads = try values.decodeIfPresent(BrowserDownloadPreferences.self, forKey: .downloads) ?? .init()
        memorySaver = (try? values.decode(BrowserMemorySaverSetting.self, forKey: .memorySaver)) ?? .oneHour
        // Version one did not record whether four hours was explicitly chosen.
        // Migrate that former default once; subsequent explicit choices survive.
        if version == 1 {
            if memorySaver == .fourHours { memorySaver = .oneHour }
            version = Self.currentVersion
        }
        quickWindowArchiveThreshold = try values.decodeIfPresent(BrowserAutoArchiveThreshold.self, forKey: .quickWindowArchiveThreshold) ?? .sixHours
        quickWindowProfilesByDomain = try values.decodeIfPresent([String: ProfileID].self, forKey: .quickWindowProfilesByDomain) ?? [:]
        safeBrowsingEnabled = try values.decodeIfPresent(Bool.self, forKey: .safeBrowsingEnabled) ?? false
        overlayScrollbars = try values.decodeIfPresent(Bool.self, forKey: .overlayScrollbars) ?? false
        allowJavaScriptFromAppleEvents = try values.decodeIfPresent(Bool.self, forKey: .allowJavaScriptFromAppleEvents) ?? false
        allowCommandLineControl = try values.decodeIfPresent(Bool.self, forKey: .allowCommandLineControl) ?? false
        automaticPictureInPicture = try values.decodeIfPresent(Bool.self, forKey: .automaticPictureInPicture) ?? true
        showsTabHoverPreviews = (try? values.decodeIfPresent(Bool.self, forKey: .showsTabHoverPreviews)) ?? false
        showsSpaceAroundPages = (try? values.decodeIfPresent(Bool.self, forKey: .showsSpaceAroundPages)) ?? false
        hasSeenBoostsIntroduction = try values.decodeIfPresent(Bool.self, forKey: .hasSeenBoostsIntroduction) ?? false
        enablesBoostsOnWebsites = try values.decodeIfPresent(Bool.self, forKey: .enablesBoostsOnWebsites) ?? true
        usesDotsForSpaceIcons = try values.decodeIfPresent(Bool.self, forKey: .usesDotsForSpaceIcons) ?? false
        profiles = try values.decode([ProfileID: BrowserProfileSettings].self, forKey: .profiles)
        spaces = try values.decode([SpaceID: BrowserSpaceSettings].self, forKey: .spaces)
        lastActiveWindowID = try values.decodeIfPresent(WindowID.self, forKey: .lastActiveWindowID)
        lastActiveSpaceID = try values.decodeIfPresent(SpaceID.self, forKey: .lastActiveSpaceID)
        // A malformed AI section falls back to "off" instead of quarantining every preference.
        ai = (try? values.decodeIfPresent(BrowserAIPreferences.self, forKey: .ai)) ?? .init()
        opensExternalLinksInQuickWindow = try values.decodeIfPresent(Bool.self, forKey: .opensExternalLinksInQuickWindow) ?? true
        if let routing = try values.decodeIfPresent(BrowserLinkRouting.self, forKey: .linkRouting) {
            linkRouting = routing
            opensExternalLinksInQuickWindow = routing.defaultDestination == .quickWindow
        } else {
            linkRouting.defaultDestination = opensExternalLinksInQuickWindow ? .quickWindow : .mostRecentSpace
        }
    }
    public func profile(_ id: ProfileID) -> BrowserProfileSettings { profiles[id] ?? .init() }
    public func space(_ id: SpaceID) -> BrowserSpaceSettings { spaces[id] ?? .init() }
}

public enum BrowserSettingsError: Error, Equatable {
    case unsupportedVersion, invalidIcon, profileInUse, lastProfile, spaceNotEmpty, unavailable, profileBeingDeleted, lastSpace, profileHasSpaces, defaultProfile
}

/// No implicit default destination: tests and private sessions stay in memory. Writes use the
/// same no-symlink, mode-0600 atomic replacement and durability policy as site permissions.
public actor BrowserSettingsStore {
    public nonisolated let isUnavailable: Bool
    private let destination: URL?
    public nonisolated let launchDocument: BrowserSettingsDocument
    var document: BrowserSettingsDocument

    /// Read-only startup snapshot, before an engine or the settings actor's executor exists.
    public static func safeBrowsingEnabledAtLaunch(destination: URL) throws -> Bool {
        guard let data = try BrowserPermissionFile.load(destination) else { return false }
        let header = try JSONDecoder().decode(Header.self, from: data)
        if header.version == 0 { return false }
        guard [1, BrowserSettingsDocument.currentVersion].contains(header.version) else {
            throw BrowserSettingsError.unsupportedVersion
        }
        let loaded = try JSONDecoder().decode(BrowserSettingsDocument.self, from: data)
        try validate(loaded)
        return loaded.safeBrowsingEnabled
    }

    /// Read-only startup snapshot of the page scrollbar style. Any unreadable or unsupported
    /// settings file keeps the standard scrollbar behavior.
    public static func overlayScrollbarsAtLaunch(destination: URL) -> Bool {
        guard let data = try? BrowserPermissionFile.load(destination),
              let header = try? JSONDecoder().decode(Header.self, from: data),
              [1, BrowserSettingsDocument.currentVersion].contains(header.version),
              let loaded = try? JSONDecoder().decode(BrowserSettingsDocument.self, from: data),
              (try? validate(loaded)) != nil else { return false }
        return loaded.overlayScrollbars
    }

    public static func unavailable() -> BrowserSettingsStore { BrowserSettingsStore(unavailable: ()) }

    private init(unavailable: Void) {
        destination = nil
        document = .init()
        launchDocument = document
        isUnavailable = true
    }

    public init(destination: URL? = nil) throws {
        isUnavailable = false
        self.destination = destination
        if let destination, let data = try BrowserPermissionFile.load(destination) {
            let header = try JSONDecoder().decode(Header.self, from: data)
            switch header.version {
            case 0:
                let legacy = try JSONDecoder().decode(LegacyDocument.self, from: data)
                var migrated = BrowserSettingsDocument()
                migrated.reducedMotion = legacy.reduceMotion.map { $0 ? .reduce : .full } ?? .system
                migrated.profiles = legacy.profiles ?? [:]
                document = migrated
            case 1, BrowserSettingsDocument.currentVersion:
                document = try JSONDecoder().decode(BrowserSettingsDocument.self, from: data)
            default: throw BrowserSettingsError.unsupportedVersion
            }
            try Self.validate(document)
        } else { document = .init() }
        launchDocument = document
    }

    public func applySync(_ value: BrowserSettingsDocument, expected: BrowserSettingsDocument) throws {
        guard document == expected else { throw BrowserSyncError.localChange }
        try publish(value)
    }

    public func snapshot() -> BrowserSettingsDocument { document }

    public func updateInteraction(_ edit: @Sendable (inout BrowserInteractionPreferences) -> Void) throws {
        var next = document
        edit(&next.interaction)
        try publish(next)
    }

    public func updateDownloads(_ edit: @Sendable (inout BrowserDownloadPreferences) -> Void) throws {
        var next = document
        edit(&next.downloads)
        try publish(next)
    }

    public func saveSiteSearch(_ entry: BrowserSiteSearch) throws {
        try entry.validate(in: document.siteSearches)
        var next = document
        if let index = next.siteSearches.firstIndex(where: { $0.id == entry.id }) { next.siteSearches[index] = entry }
        else {
            guard !entry.id.hasPrefix("builtin.") else { throw BrowserSiteSearchError.missingEntry }
            next.siteSearches.append(entry)
        }
        try publish(next)
    }

    public func setSiteSearchEnabled(_ id: String, _ enabled: Bool) throws {
        guard var entry = document.siteSearches.first(where: { $0.id == id }) else { throw BrowserSiteSearchError.missingEntry }
        entry.isEnabled = enabled
        try saveSiteSearch(entry)
    }

    public func removeSiteSearch(_ id: String) throws {
        guard let entry = document.siteSearches.first(where: { $0.id == id }) else { throw BrowserSiteSearchError.missingEntry }
        guard !entry.isBuiltIn else { throw BrowserSiteSearchError.builtInRemoval }
        var next = document
        next.siteSearches.removeAll { $0.id == id }
        try publish(next)
    }

    public func setProfile(_ settings: BrowserProfileSettings, for id: ProfileID) throws {
        var next = document
        next.profiles[id] = settings
        try publish(next)
    }

    /// Apply a field edit to the latest profile and durably publish in one actor turn.
    public func updateProfile(_ id: ProfileID, _ edit: @Sendable (inout BrowserProfileSettings) -> Void) throws {
        var next = document
        var settings = next.profile(id)
        edit(&settings)
        next.profiles[id] = settings
        try publish(next)
    }

    public func setSpace(_ settings: BrowserSpaceSettings, for id: SpaceID) throws {
        var next = document
        next.spaces[id] = settings
        try publish(next)
    }

    /// Read, mutate and durably publish in one actor turn, retaining fields edited by other callers.
    public func updateSpace(_ id: SpaceID, _ edit: @Sendable (inout BrowserSpaceSettings) -> Void) throws {
        var next = document
        var settings = next.space(id)
        edit(&settings)
        next.spaces[id] = settings
        try publish(next)
    }

    /// Prepare the field edit before taking ownership admission. No caller
    /// callback or actor hop occurs inside the durable publication barrier.
    public func updateSpace(_ id: SpaceID, authority: BrowserSpaceSettingsAuthority,
                            _ edit: @Sendable (inout BrowserSpaceSettings) -> Void) throws {
        guard authority.spaceID == id else { throw BrowserStoreError.staleContext }
        var next = document
        var settings = next.space(id)
        edit(&settings)
        next.spaces[id] = settings
        try authority.publish { try publish(next) }
    }

    public func setLastActiveWindow(_ windowID: WindowID, spaceID: SpaceID) throws {
        var next = document
        next.lastActiveWindowID = windowID
        next.lastActiveSpaceID = spaceID
        try publish(next, fullSync: false)
    }

    public func setOpensExternalLinksInQuickWindow(_ enabled: Bool) throws {
        var next = document
        next.opensExternalLinksInQuickWindow = enabled
        next.linkRouting.defaultDestination = enabled ? .quickWindow : .mostRecentSpace
        try publish(next)
    }

    func updateLinkRouting(_ edit: (inout BrowserLinkRouting) -> Void) throws {
        var next = document
        edit(&next.linkRouting)
        next.opensExternalLinksInQuickWindow = next.linkRouting.defaultDestination == .quickWindow
        try publish(next)
    }

    public func setReducedMotion(_ setting: BrowserReducedMotionSetting) throws {
        var next = document
        next.reducedMotion = setting
        try publish(next)
    }

    public func setMemorySaver(_ setting: BrowserMemorySaverSetting) throws {
        var next = document
        next.memorySaver = setting
        try publish(next)
    }

    public func setSafeBrowsingEnabled(_ enabled: Bool) throws {
        var next = document
        next.safeBrowsingEnabled = enabled
        try publish(next)
    }

    public func setOverlayScrollbars(_ enabled: Bool) throws {
        var next = document
        next.overlayScrollbars = enabled
        try publish(next)
    }

    public func setAllowJavaScriptFromAppleEvents(_ enabled: Bool) throws {
        var next = document
        next.allowJavaScriptFromAppleEvents = enabled
        try publish(next)
    }

    public func setAllowCommandLineControl(_ enabled: Bool) throws {
        var next = document
        next.allowCommandLineControl = enabled
        try publish(next)
    }

    public func setAutomaticPictureInPicture(_ enabled: Bool) throws {
        var next = document
        next.automaticPictureInPicture = enabled
        try publish(next)
    }

    public func setShowsTabHoverPreviews(_ enabled: Bool) throws {
        var next = document
        next.showsTabHoverPreviews = enabled
        try publish(next)
    }

    public func setShowsSpaceAroundPages(_ enabled: Bool) throws {
        var next = document
        next.showsSpaceAroundPages = enabled
        try publish(next)
    }

    /// Site entries are normalized and de-duplicated before they are saved.
    public func updateAI(_ edit: @Sendable (inout BrowserAIPreferences) -> Void) throws {
        var next = document
        edit(&next.ai)
        var seen = Set<String>()
        next.ai.disabledSites = next.ai.disabledSites.compactMap(BrowserAIPolicy.site(from:)).filter { seen.insert($0).inserted }
        try publish(next)
    }

    public func markBoostsIntroductionSeen() throws {
        var next = document
        next.hasSeenBoostsIntroduction = true
        try publish(next)
    }

    public func setUsesDotsForSpaceIcons(_ enabled: Bool) throws {
        var next = document
        next.usesDotsForSpaceIcons = enabled
        try publish(next)
    }

    public func setEnablesBoostsOnWebsites(_ enabled: Bool) throws {
        var next = document
        next.enablesBoostsOnWebsites = enabled
        try publish(next)
    }

    public func removeSpace(_ id: SpaceID) throws {
        var next = document
        next.spaces[id] = nil
        next.linkRouting.removeSpaces([id])
        next.opensExternalLinksInQuickWindow = next.linkRouting.defaultDestination == .quickWindow
        if next.lastActiveSpaceID == id { next.lastActiveSpaceID = nil; next.lastActiveWindowID = nil }
        try publish(next)
    }

    public func removeProfile(_ id: ProfileID, spaces: Set<SpaceID>) throws {
        var next = document
        next.profiles[id] = nil
        next.quickWindowProfilesByDomain = next.quickWindowProfilesByDomain.filter { $0.value != id }
        next.spaces = next.spaces.filter { !spaces.contains($0.key) }
        next.linkRouting.removeSpaces(spaces)
        next.opensExternalLinksInQuickWindow = next.linkRouting.defaultDestination == .quickWindow
        try publish(next)
    }

    private var needsDurabilityRetry = false

    func publish(_ next: BrowserSettingsDocument, fullSync: Bool = true) throws {
        guard !isUnavailable else { throw BrowserSettingsError.unavailable }
        guard next != document || needsDurabilityRetry else { return }
        try Self.validate(next)
        if let destination {
            defer { BrowserSyncLocalChanges.post() }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            do { try BrowserPermissionFile.save(encoder.encode(next), to: destination, fullSync: fullSync) }
            catch BrowserPermissionFile.Failure.committedButNotDurable {
                document = next
                needsDurabilityRetry = true
                throw BrowserPermissionFile.Failure.committedButNotDurable
            }
        }
        document = next
        needsDurabilityRetry = false
    }

    private static func validate(_ document: BrowserSettingsDocument) throws {
        guard document.version == BrowserSettingsDocument.currentVersion else { throw BrowserSettingsError.unsupportedVersion }
        guard document.quickWindowArchiveThreshold.isValid else { throw BrowserOrganizationError.invalidThreshold }
        guard document.linkRouting.rules.allSatisfy(\.isValid),
              Set(document.linkRouting.rules.map(\.id)).count == document.linkRouting.rules.count else {
            throw BrowserLinkRoutingError.invalidRule
        }
        guard Set(document.siteSearches.map(\.id)).count == document.siteSearches.count,
              BrowserSiteSearch.builtIns.allSatisfy({ builtin in document.siteSearches.contains { $0.id == builtin.id } }) else {
            throw BrowserSiteSearchError.builtInRemoval
        }
        for entry in document.siteSearches { try entry.validate(in: document.siteSearches) }
        for settings in document.spaces.values {
            guard BrowserSpaceSettings.isValidIcon(settings.icon), settings.iconSelection.isValid else {
                throw BrowserSettingsError.invalidIcon
            }
        }
    }
    private struct Header: Decodable { let version: Int }
    /// Compatibility schema for a boolean override, before the explicit system option.
    private struct LegacyDocument: Decodable {
        let reduceMotion: Bool?
        let profiles: [ProfileID: BrowserProfileSettings]?
    }
}
