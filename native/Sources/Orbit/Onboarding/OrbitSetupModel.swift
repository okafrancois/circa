import AppKit
import BrowserCore
import BrowserShell

/// A clean first launch keeps its choices in memory. An interrupted older import still
/// uses its own recovery record and offline importer.
@MainActor
final class OrbitSetupModel: ObservableObject {
    enum Page: Int, CaseIterable { case importing, space, demo, configure }
    enum Sheet: Int, Identifiable {
        case helpers, tools
        var id: Int { rawValue }
    }
    struct Tools: Equatable {
        var install = false
        var control = false
        var skills = Set<String>()
        var installWithControl = false

        mutating func authorize() {
            installWithControl = !install
            install = true
            control = true
        }

        mutating func stop() {
            if installWithControl { install = false }
            control = false
            installWithControl = false
        }
    }

    struct Choices {
        var provider: BrowserAIProviderID?
        var readPage = false
        var helpers = BrowserAIHelperPreferences()
        var tools = Tools()
        var hasChanges: Bool { provider != nil || tools.install || !tools.skills.isEmpty }
    }

    @Published var page = Page.importing
    @Published var sheet: Sheet?
    @Published var sources: [OrbitOnboardingSource]?
    @Published var source: OrbitOnboardingSource?
    @Published var profile: String?
    @Published var syncAvailability = OrbitOnboardingSyncAvailability.unavailable
    @Published var sync = false
    @Published var pins: [Int] = []
    @Published var summarized = false
    @Published var choices = Choices()
    @Published var busy = false
    @Published var error: String?
    @Published var confirming = false
    @Published var draft = Choices()
    var goBackToWelcome: (() -> Void)?
    var load: () async -> ([OrbitOnboardingSource], OrbitOnboardingSyncAvailability) = { ([], .unavailable) }
    var checkProviders: () -> Void = {}
    var apply: (BrowserOnboardingRecord, Choices) async throws -> Void = { _, _ in }
    private var loading = false
    let sites = BrowserOnboardingFavourite.starter
    let ai: OrbitAIService
    let synthetic: Bool

    init(ai: OrbitAIService, synthetic: Bool) {
        self.ai = ai
        self.synthetic = synthetic
    }

    var selected: [BrowserOnboardingFavourite] {
        pins.map { index in
            var item = sites[index]
            item.selected = true
            if item.url.host == "calendar.google.com" { item.title = uiText("Google Calendar") }
            return item
        }
    }

    func start() {
        guard sources == nil, !loading else { return }
        loading = true
        Task {
            let (options, availability) = await load()
            sources = options
            syncAvailability = availability
            loading = false
        }
    }

    func togglePin(_ index: Int) {
        guard sites.indices.contains(index) else { return }
        if let position = pins.firstIndex(of: index) { pins.remove(at: position) }
        else { pins.append(index) }
    }

    func select(_ browser: OrbitOnboardingSource?) {
        source = browser
        profile = browser?.profiles.first?.directory
    }

    func back() {
        guard !busy else { return }
        error = nil
        if page == .configure { choices = Choices() }
        if let previous = Page(rawValue: page.rawValue - 1) { page = previous }
        else { goBackToWelcome?() }
    }

    func configure() {
        page = .configure
        if !synthetic { checkProviders() }
    }

    func setControl(_ enabled: Bool) {
        if enabled { confirming = true }
        else if sheet == .tools { draft.tools.stop() }
        else { choices.tools.stop() }
    }

    func authorize() {
        confirming = false
        if sheet == .tools { draft.tools.authorize() } else { choices.tools.authorize() }
    }

    func finish(includeAI: Bool = false) {
        guard !busy, sheet == nil, !confirming else { return }
        busy = true
        error = nil
        var record = BrowserOnboardingRecord(state: .completed, step: .finish, importChoice: source?.choice(profile: profile),
                                             syncChoice: sync ? true : nil)
        record.favourites = selected
        let config = includeAI ? choices : Choices()
        Task {
            do { try await apply(record, config) }
            catch {
                self.error = error.localizedDescription
                busy = false
            }
        }
    }
}

@MainActor
enum OrbitSetupArt {
    static func sky(hour: Int) -> String {
        switch hour {
        case 7..<18: "day"
        case 18..<21: "dusk"
        default: "night"
        }
    }

    static let landscape = BrowserText.secondaryBrandResource("setup-" + sky(hour: Calendar.current.component(.hour, from: Date())),
                                                               extension: "webp").flatMap(NSImage.init(contentsOf:)) ?? NSImage()

    private static let artwork = Dictionary(uniqueKeysWithValues: ["youtube", "google", "gmail", "slack", "github", "figma", "calendar", "spotify"].map { name in
        let data = BrowserText.secondaryBrandResource("setup-" + name, extension: "png").flatMap { try? Data(contentsOf: $0) }
        return (name, (png: data, image: data.flatMap(NSImage.init(data:)) ?? NSImage()))
    })

    private static func key(_ site: BrowserOnboardingFavourite) -> String {
        switch site.url.host {
        case "mail.google.com": "gmail"
        case "calendar.google.com": "calendar"
        default: site.url.host?.split(separator: ".").dropLast().last.map(String.init) ?? ""
        }
    }

    static func icon(_ site: BrowserOnboardingFavourite) -> NSImage { artwork[key(site)]?.image ?? NSImage() }
    static func png(_ site: BrowserOnboardingFavourite) -> Data? { artwork[key(site)]?.png }
}
