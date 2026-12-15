import AppKit
import Combine
import BrowserCore
import BrowserEngine
import BrowserShell

/// One browser window, independent of the web engine: it places `Surface.hostView` views and
/// reacts to engine events through `BrowserEngineSurfaceDelegate`.
/// This file keeps stored state, lifetime, the session projection and every `@objc` entry
/// point (Swift forbids `@objc` members in extensions of generic classes). Feature behaviour
/// lives in `BrowserWindowController+<Feature>.swift` extensions in the feature folders; see
/// `docs/native-port/module-map.md`.
@MainActor
final class BrowserWindowController<Engine: BrowserEngine>: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    typealias Surface = Engine.Surface

    var aiStatusObservation: AnyCancellable?
    weak var aiService: OrbitAIService?
    var aiProfileID: ProfileID?
    var aiConversation: BrowserAIConversation?
    var errand: BrowserAIErrand?
    var errandFolder: FolderID?
    var errandOwner: BrowserOrganizationSnapshot?
    var errandTabs: Set<TabID> = []
    var errandDraft = false
    var errandHost: NSView?
    var errandObservation = UUID()
    var errandNavigationAdmission: BrowserSidebarSelectionAdmission?
    var errandOpening: TabID?
    var errandStarting = false
    var errandOpeningURL: URL?
    var errandRenderedApprovalID: UUID?
    var errandCardSurfaceID: ObjectIdentifier?
    var errandSummaryID = TabID()
    var errandEpoch = UUID()
    var errandStartAdmission: BrowserSidebarSelectionAdmission?
    var errandStartChoice: BrowserAIModelChoice?
    var errandStartPreferences: BrowserAIPreferences?
    var errandStartTask: Task<Void, Never>?
    var errandNavigationGrants: [ObjectIdentifier: BrowserErrandNavigationGrant] = [:]
    var errandLeases: [UUID: (any BrowserAIErrandPageReading, BrowserAIErrandPage)] = [:]
    var errandGuardedSurfaces: Set<ObjectIdentifier> = []
    var assistantHost: NSView?
    lazy var tidyHelpers = BrowserTidyHelpers(owner: self)
    var tidyDownloadPanel: NSPanel?
    var tidyDownloadSpace: SpaceID?
    var writingHelp: BrowserWritingHelp?
    var linkPreviewHelp: BrowserLinkPreviewHelp?
    let linkStatus = BrowserLinkStatus(frame: .zero)
    lazy var todayTidy = BrowserTodayTidy(owner: self)

    let id: UUID
    let engine: Engine
    let historyObserver: BrowserHistoryEngineObserver<Surface>
    private let onClose: () -> Void
    private let onActivate: () -> Void
    private(set) var session: BrowserWindowSession<Surface>!
    var tabSuspension: BrowserTabSuspensionController<Engine>!
    var resources: BrowserWindowResources<Engine>!

    // MARK: Address and navigation controls
    let addressField = OrbitLocationField()
    let backButton = BrowserNavigationGlyphButton(glyph: nil, label: OrbitShellText.back)
    let forwardButton = BrowserNavigationGlyphButton(glyph: nil, label: OrbitShellText.forward)
    let reloadButton = OrbitGlyphButton(glyph: nil, label: OrbitShellText.reload)
    var addressResolver = AddressResolver()
    let translationPages: BrowserTranslationPages
    lazy var translation = BrowserTranslationController(owner: self)
    lazy var capture = BrowserCaptureController(owner: self)
    lazy var pageSaver = BrowserPageSaveController(owner: self)
    var settingsPreferences: BrowserWindowSettings?
    /// The open theme editor of this window, previewing its draft on the window.
    var tabIconPicker: SpaceIconPicker?
    var pinnedURLEditor: PinnedURLEditor?
    var themeEditor: OrbitThemeEditorController?
    let themeUndoManager = OrbitThemeUndoManager()
    var themeEditors: OrbitThemeEditorRegistry? {
        didSet { themeUndoManager.registry = themeEditors }
    }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { themeUndoManager }

    // MARK: Window shell (theme, frame, sidebar presentation)
    let windowShell = OrbitWindowShell()

    // MARK: Sidebar
    let sidebar = BrowserSidebarView()
    var updateObservation: AnyCancellable?
    lazy var extensionControls = BrowserExtensionsController(owner: self)
    lazy var passwordPrompt = BrowserPasswordPromptPresenter(owner: self)
    let sidebarIcons = FavoriteIconPipeline<Surface>()
    var sidebarActivityObserver: BrowserHookRegistration?
    var onTearOffTab: ((SidebarDragPayload, NSPoint) -> Void)?
    var restoresFullScreen = false
    let folderPreview = FolderPreviewController<Surface>()
    let richTabPreview = RichTabPreviewController()
    var favorites: BrowserFavoritesController<Engine>!
    var sidebarWidth: NSLayoutConstraint!
    var sidebarLeading: NSLayoutConstraint!
    var isSidebarVisible = true
    /// View > Show/Hide Toolbar, mirrored from the settings document when one is attached.
    var isToolbarVisible = false

    // MARK: Content card
    let contentCard = BrowserContentCardView()
    let split = BrowserSplitPresentation()
    var displayedOccurrenceID: TabOccurrenceID?
    var displayedSpaceID: SpaceID?

    // MARK: Find
    let findSession: BrowserFindSession<Surface>
    var findBarStorage: BrowserFindBarView?
    var findBar: BrowserFindBarView {
        if let findBarStorage { return findBarStorage }
        let view = BrowserFindBarView()
        findBarStorage = view
        if let root = window?.contentView { installFindBar(in: root) }
        return view
    }
    var findAnswer: BrowserAIConversation?
    var findAnswerIsCurrent: (() -> Bool)?
    weak var findOwner: Surface?
    var displayedFindDocumentGeneration: UInt64 = 0
    weak var focusBeforeFind: NSResponder?
    var shouldReturnFindFocus = false

    // MARK: Page zoom
    let zoomButton = NSButton()
    weak var zoomOwner: Surface?
    var zoomDocumentGeneration: UInt64 = 0

    var siteControls: BrowserSiteControls<Engine>!
    /// Tabs of this window with controllable media; see BrowserWindowController+BackgroundMedia.
    let backgroundMedia = BrowserBackgroundMediaSessions<Engine.Surface>()
    var backgroundMediaObserver: BrowserHookRegistration?
    /// Sidebar player binding: called when `backgroundMediaSessions` may have changed.
    var onBackgroundMediaChange: (() -> Void)?
    let mediaPlayerState = SidebarMediaPlayerState()
    let developerToolbar = BrowserDeveloperToolbar()
    let optionalToolbar = BrowserOptionalToolbar()
    var toolbarAddressMenuOwner: AnyObject?
    var developerToolbarProfile: ProfileID?
    weak var pageTintSurface: Surface?
    lazy var sharing = BrowserSharingController(owner: self)

    let archive = BrowserArchivePresentation()
    let library = BrowserLibraryPresentation()
    weak var liveFoldersRuntime: BrowserLiveFoldersRuntime?
    var skillsSyncRuntime: BrowserSyncRuntime?
    var skillsRuntime: BrowserSkillsRuntime?
    var skillSelection: (source: BrowserAIContextSource, text: String)?
    var skillDraft = BrowserSkillDraft()
    var boostsRuntime: BrowserBoostsRuntime?
    var boostEditor: BrowserBoostEditorController?
    let addressSecurityObservation = BrowserSecurityObservation()
    var boostTask: Task<Void, Never>?
    var boostsIntroduced = false
    var bookmarkTransfer: BrowserBookmarkTransferController<Engine>?

    // MARK: Downloads
    let downloadFeedback = SidebarDownloadFeedback()
    let downloadHoverPopover = SidebarHoverPopover(closeDelay: 0.1)
    let downloads: BrowserDownloadsController
    lazy var downloadsPane = BrowserDownloadsPane()
    var downloadsProfileID: ProfileID?

    // MARK: Tab switcher
    var tabSwitcher: BrowserTabSwitcher<Engine>!
    var palette: BrowserPaletteController<Engine>!

    // MARK: Peek
    let peek = BrowserPeekController<Surface>()

    // MARK: Page surfaces (CH-ESSENTIALS)
    /// Open page context menu and element fullscreen; see `…+PageInteraction.swift`.
    let pageInteraction = BrowserPageInteractionState()
    /// Native window fullscreen for element fullscreen. The hidden smoke replaces it (a window it
    /// never shows must not enter fullscreen).
    var toggleNativeFullScreen: (NSWindow) -> Void = { $0.toggleFullScreen(nil) }

    // MARK: Engine events
    /// Feature observers and new-target routes; see `BrowserSurfaceEventHooks`.
    let engineEventHooks = BrowserSurfaceEventHooks<Surface>()

    // MARK: New targets created by the engine
    struct NativeCreation {
        let surface: Surface
        let adoption: Task<TabOccurrenceID?, Never>
        let previousContext: Task<BrowserContext?, Never>
        let sourceOccurrenceID: TabOccurrenceID
        let foreground: Bool
        let inputToken: UUID
        /// Set by the first main-frame commit, the contract's "displayable" signal: later downloads
        /// belong to the target itself, and the target is promoted then (never on a response).
        var hasCommitted = false
    }
    var onMoveSpaceToProfile: ((SpaceID, ProfileID, ProfileID) async throws -> Void)?
    var onCreateSpaceProfile: ((String) async throws -> ProfileID)?
    var onDeleteSpace: ((SpaceID, ProfileID) async throws -> Void)?
    var nativeCreations: [ObjectIdentifier: NativeCreation] = [:]
    var extensionTabOpenings = ExtensionTabOpenings()
    var pendingNativeClosures: Set<ObjectIdentifier> = []
    var explicitInputToken = UUID()
    struct NativePromotion {
        let id = UUID()
        let surface: Surface
        let intent: BrowserSelectionIntent
    }
    var nativePromotion: NativePromotion?
    var promotionsAwaitingAdoption = 0

    var provisionalCloses: Set<ObjectIdentifier> = []
    var provisionalDownloads: [ObjectIdentifier: [BrowserDownloadKey]] = [:]

    // MARK: Engine windows
    /// Model windows announced to the engine with this NSWindow (`shellWindowDidOpen`).
    var engineWindowIDs: Set<WindowID> = []
    /// The latest sidebar order published to the engine (`publishTabOrder`).
    var publishedTabOrder: (windowID: WindowID?, surfaces: [ObjectIdentifier]) = (nil, [])

    // MARK: Window coordination
    private let onStateChange: () -> Void
    private let onMetadataStateChange: () -> Void
    private let onCatalogChange: (BrowserCatalogSnapshot) -> Void
    private let onInput: ((@escaping @MainActor (BrowserWindowController) -> Void) -> Void)?
    private var publishedCatalog: BrowserCatalogSnapshot?
    private let onRetire: (BrowserWindowSession<Surface>) -> Void
    var windowedFrame: NSRect?
    let savesSessionLocally: Bool
    let isPrivateWindow: Bool
    var launchNewTab = BrowserLaunchNewTab()
    private(set) var isPreparingForTermination = false
    private var isDispatchingAcceptedCommand = false
    var acceptsCommands: Bool { !isPreparingForTermination || isDispatchingAcceptedCommand }

    init(
        id: UUID,
        store: BrowserStore,
        spaceID: SpaceID,
        engine: Engine,
        restoringWindowID: WindowID? = nil,
        opensInitialTab: Bool = true,
        savesSessionLocally: Bool = false,
        isPrivateWindow: Bool = false,
        downloads: BrowserDownloadsController = BrowserDownloadsController(),
        history: BrowserHistoryRecorder = BrowserHistoryRecorder(),
        translationPages: BrowserTranslationPages = BrowserTranslationPages(),
        rescue: BrowserSurfaceContainer<Engine.Surface>? = nil,
        onInput: ((@escaping @MainActor (BrowserWindowController) -> Void) -> Void)? = nil,
        onCatalogChange: @escaping (BrowserCatalogSnapshot) -> Void = { _ in },
        onMetadataStateChange: (() -> Void)? = nil,
        onStateChange: @escaping () -> Void = {},
        onRetire: @escaping (BrowserWindowSession<Surface>) -> Void = { _ in },
        onClose: @escaping () -> Void,
        onActivate: @escaping () -> Void
    ) {
        BrowserPerformance.mark(.windowPropertiesReady)
        self.translationPages = translationPages
        self.id = id
        self.engine = engine
        self.onClose = onClose
        self.onActivate = onActivate
        self.onStateChange = onStateChange
        self.onMetadataStateChange = onMetadataStateChange ?? onStateChange
        self.onCatalogChange = onCatalogChange
        self.onInput = onInput
        self.onRetire = onRetire
        self.savesSessionLocally = savesSessionLocally
        self.isPrivateWindow = isPrivateWindow
        self.downloads = downloads
        self.library.history.recorder = history
        self.historyObserver = BrowserHistoryEngineObserver(recorder: history, resolveProfile: engine.profile(for:))
        findSession = BrowserFindSession<Surface>()
        let window = OrbitBrowserWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1020, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.applyContentPrivacy(isPrivate: isPrivateWindow)
        window.title = isPrivateWindow ? uiText("Private") : uiText("Circa")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .windowBackgroundColor
        window.minSize = NSSize(width: 600, height: 400)
        window.center()
        BrowserPerformance.mark(.nativeWindowReady)
        super.init(window: window)
        siteControls = BrowserSiteControls<Engine>(owner: self)
        favorites = BrowserFavoritesController<Engine>(owner: self)
        palette = BrowserPaletteController(owner: self)
        window.delegate = self
        configureContent()
        sidebar.isPrivate = isPrivateWindow
        if isPrivateWindow {
            contentCard.emptyStateTitle = uiText("Private")
            contentCard.emptyStateDetail = uiText("Your browsing history is not saved.")
        }
        installDownloadFeedback()
        historyObserver.install(in: engineEventHooks)
        // The session can outlive this controller (retirement tracking, queued commands). A call
        // after the controller is gone fails explicitly (`surfaceUnavailable`) instead of relying
        // on a lifetime convention.
        let makeSurface: (ProfileID, URL) -> Surface? = { [weak self] profileID, _ in
            guard let self else { return nil }
            let surface = engine.makeSurface(profileID: profileID, delegate: self)
            bindSurface(surface)
            return surface
        }
        // Ownership and placement are recorded before the first load starts.
        let startSurface: (Surface, URL) -> Void = { [weak self] surface, url in
            if url.absoluteString != "about:blank" {
                self?.restoreLocalDocumentGrant(for: surface, target: url)
                if engine.kind == .chromium, BrowserNavigationPolicy.isChromiumSettingsURL(url) {
                    BrowserNavigationPolicy.authorizeChromiumSettings(for: surface)
                }
                surface.navigate(to: url)
            }
        }
        if let restoringWindowID {
            session = BrowserWindowSession(store: store, restoringWindowID: restoringWindowID,
                                           makeSurface: makeSurface, startSurface: startSurface)
        } else {
            session = BrowserWindowSession(store: store, spaceID: spaceID,
                                           makeSurface: makeSurface, startSurface: startSurface)
        }
        session.surfaceLoadingPolicy = .visibleOnly
        tabSuspension = BrowserTabSuspensionController(owner: self, store: store)
        resources = BrowserWindowResources(owner: self)
        session.rescueContainer = rescue
        tabSwitcher = BrowserTabSwitcher(owner: self)
        session.onSurfaceMembershipChange = { [weak self] surface, membership in
            self?.surfaceMembershipDidChange(surface, membership)
        }
        session.onChange = { [weak self] in
            let perfStart = BrowserPerformance.begin()
            defer { BrowserPerformance.end(.windowRender, since: perfStart) }
            self?.reconcileLaunchNewTab()
            self?.bookmarkTransfer?.contextDidChange()
            self?.renderSession(selection: self?.session.selectionChangeTabIDs)
            self?.reconcileBackgroundMedia()
            if self?.session.selectionChangeTabIDs != nil { self?.onMetadataStateChange() }
            else { self?.onStateChange() }
        }
        session.onMetadataChange = { [weak self] ids in
            guard let self else { return }
            if session.activeSplit != nil { refreshSplitMetadata(ids) }
            sidebar.applyMetadata(ids, organization: session.organization)
            folderPreview.intent.reconcile(session.organization)
            richTabPreview.reconcile()
            palette.renderContext()
            if ids.contains(where: { session.organizationTab($0).map { if case .favorites = $0.section { return true }; return false } == true }) {
                favorites.applyMetadata(ids)
            }
            self.onMetadataStateChange()
        }
        session.onError = { _ in NSSound.beep() }
        session.observeOrganizationChanges()
        findSession.onChange = { [weak self] in self?.renderFind() }
        findSession.onFocusReturn = { [weak self] surface in self?.returnFocusAfterFind(on: surface) }
        downloads.observeChanges(id) { [weak self] delta in
            self?.tidyHelpers.downloadChanges(delta)
            self?.renderDownloadFeedback()
            self?.renderDownloads(delta: delta)
            if delta.historyChanged || delta.changed.contains(where: { $0.state == .complete }) {
                self?.renderLibraryMedia()
            }
        }
        installBackgroundMedia()
        installSidebarMediaPlayer()
        if restoringWindowID == nil && opensInitialTab { openTab() }
    }

    required init?(coder: NSCoder) {
        return nil
    }

    // MARK: Window lifetime

    func windowDidMove(_ notification: Notification) { windowPlacementDidChange() }
    func windowDidResize(_ notification: Notification) { windowPlacementDidChange() }
    func windowWillEnterFullScreen(_ notification: Notification) { windowedFrame = window?.frame }

    func windowPlacementDidChange() {
        guard session != nil, let window, !window.styleMask.contains(.fullScreen), !windowShell.isFullScreen else { return }
        windowedFrame = window.frame
        onMetadataStateChange()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        onActivate()
        passwordPrompt.render()
        presentLaunchNewTabIfReady()
        // Detached swipe pages need not compete with the first window transaction.
        Task { [weak self] in
            guard let self, !session.isClosed else { return }
            sidebar.spaceSwipe.validate(catalog: session.catalog, active: session.snapshot?.activeSpaceID)
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { resources?.reconcile() }

    func windowDidResignKey(_ notification: Notification) {
        linkStatus.dismiss()
        passwordPrompt.close()
    }

    func windowWillClose(_ notification: Notification) {
        linkStatus.dismiss()
        linkPreviewHelp?.close()
        linkPreviewHelp = nil
        todayTidy.close()
        tidyHelpers.cancel()
        if let panel = tidyDownloadPanel { window?.removeChildWindow(panel); panel.orderOut(nil); tidyDownloadPanel = nil }
        writingHelp?.close()
        writingHelp = nil
        cancelFindAnswer()
        stopErrand()
        aiConversation?.close()
        tabIconPicker?.cancel()
        pinnedURLEditor?.complete(save: false)
        translation.close()
        passwordPrompt.close()
        pageTintSurface?.setPageTintObservationEnabled(false)
        pageTintSurface = nil
        boostTask?.cancel()
        boostEditor?.close()
        library.boostsTask?.cancel()
        capture.cancel()
        tabSuspension.close()
        resources.close()
        extensionControls.close()
        bookmarkTransfer?.cancel()
        library.isPresented = false
        library.drawer.finishClosing()
        folderPreview.shutdown()
        richTabPreview.shutdown()
        sidebar.spaceSwipe.detach()
        library.swipe.detach()
        themeEditor?.close(animated: false)
        library.history.stop()
        archive.task?.cancel()
        tabSwitcher.shutdown()
        favorites.shutdown()
        sidebarActivityObserver?.cancel()
        sidebarActivityObserver = nil
        backgroundMediaObserver?.cancel()
        backgroundMediaObserver = nil
        shutDownSidebarMediaPlayer()
        backgroundMedia.removeAll()
        sidebarIcons.clear()
        downloads.sourceWindowClosed(session.snapshot?.id)
        siteControls.cancelPermission()
        downloads.stopObserving(id)
        stopDownloadFeedback()
        findSession.shutdown()
        session.close()
        releaseEngineWindows()
        onRetire(session)
        onClose()
    }

    /// Termination after the session was saved: releases every live document of this window
    /// without touching the model, so the saved session stays exactly as written.
    func retireForTermination() {
        translation.close()
        boostTask?.cancel(); boostEditor?.close(); library.boostsTask?.cancel()
        library.isPresented = false
        library.drawer.finishClosing()
        sidebar.spaceSwipe.detach()
        library.swipe.detach()
        freezeCommandsForTermination()
        downloads.stopObserving(id)
        stopDownloadFeedback()
        findSession.shutdown()
        session.retireForApplicationTermination()
    }

    func freezeCommandsForTermination() {
        passwordPrompt.close()
        extensionControls.close()
        bookmarkTransfer?.cancel()
        library.revokeSelections()
        siteControls.cancelPermission()
        isPreparingForTermination = true
        window?.ignoresMouseEvents = true
        sidebar.setCommandsEnabled(false)
    }

    /// Only the application router uses this for commands accepted before termination began.
    func performAcceptedCommand(_ action: () -> Void) {
        let previous = isDispatchingAcceptedCommand
        isDispatchingAcceptedCommand = true
        defer { isDispatchingAcceptedCommand = previous }
        action()
    }

    func prepareForTermination() {
        freezeCommandsForTermination()
        for surface in session.ownedSurfaces {
            // Drain the final engine title even when its display-cycle batch has not fired.
            session.updatePageTitle(for: surface, to: surface.navigationState.title)
            surface.stopLoading()
            if let url = surface.currentURL {
                session.updateDestination(for: surface, to: url)
            }
        }
    }

    func cancelTerminationPreparation() {
        isPreparingForTermination = false
        window?.ignoresMouseEvents = false
        sidebar.setCommandsEnabled(true)
        for surface in session.ownedSurfaces {
            surface.cancelStoppedNavigationTracking()
            surfaceDidChange(surface)
        }
    }

    // MARK: Input routing

    func recordExplicitInput() {
        explicitInputToken = UUID()
        nativePromotion?.intent.revoke()
    }

    func submitInput(_ action: @escaping @MainActor (BrowserWindowController) -> Void) {
        guard acceptsCommands else { return }
        recordExplicitInput()
        if let onInput { onInput(action) }
        else { action(self) }
    }

    // MARK: Surface ownership

    func owns(_ surface: Surface) -> Bool {
        !session.isClosed && session.occurrenceID(for: surface) != nil
    }

    /// Makes this window the receiver of a surface's engine events and observations, in the same
    /// turn as the surface's creation for, or acceptance into, this window.
    func bindSurface(_ surface: Surface) {
        OrbitUnsavedInputGuard.register(surface)
        let key = ObjectIdentifier(surface)
        surface.delegate = self
        surface.onChange = { [weak self, weak surface] in
            if let surface { self?.surfaceDidChange(surface) }
        }
        surface.onDispose = { [weak self, weak surface] in
            if let self, errandGuardedSurfaces.contains(key) { stopErrand(); errandGuardedSurfaces.remove(key) }
            if let surface { OrbitUnsavedInputGuard.clear(surface) }
            self?.nativeCreations.removeValue(forKey: key)
            self?.pendingNativeClosures.remove(key)
            if let surface {
                self?.findSession.retire(surface)
                self?.pageSurfaceDidLeave(surface)
            }
        }
    }

    let sidebarMetadataCoalescer = SidebarMetadataCoalescer()
    var sidebarChromeSurfaces: Set<ObjectIdentifier> = []
    var sidebarMediaSurfaces: [ObjectIdentifier: Surface] = [:]
    var sidebarMetadataIDs: Set<TabID> = []
    var sidebarSurfaceValues: [TabOccurrenceID: SidebarEngineMetadata] = [:]
    var sidebarMetadataValues: [TabOccurrenceID: SidebarEngineMetadata] = [:]
    var sidebarMetadataSurfaces: [ObjectIdentifier: (Surface, UInt64)] = [:]

    func surfaceDidChange(_ surface: Surface) {
        if surface.isSuspended { OrbitUnsavedInputGuard.clear(surface) }
        guard !isPreparingForTermination, owns(surface) else { return }
        if let occurrence = session.occurrenceID(for: surface) {
            let value = SidebarEngineMetadata(generation: surface.documentGeneration,
                url: surface.currentURL, title: surface.navigationState.title)
            let previous = sidebarSurfaceValues[occurrence]
            sidebarSurfaceValues[occurrence] = value
            if let url = value.url, previous?.url != url || previous?.generation != value.generation {
                session.updateDestination(for: surface, to: url)
            }
            if session.selectedSurface === surface,
               previous?.title != value.title || previous?.generation != value.generation {
                session.updatePageTitle(for: surface, to: value.title)
            }
        }
        sidebarChromeSurfaces.insert(ObjectIdentifier(surface))
        queueSidebarMetadata(for: surface, persist: session.selectedSurface !== surface)
        refreshNavigation(for: surface)
        engineEventHooks.emit(.stateChanged, for: surface)
    }

    // MARK: Session projection

    /// The single projection of session state onto the window. Each feature contributes one
    /// render call; feature logic stays in its extension.
    func renderSession(selection: Set<TabID>? = nil) {
        tidyHelpers.reconcile()
        SpaceSwipeTrace.interval("RenderSession") { renderSessionProjection(selection: selection) }
    }

    private func renderSessionProjection(selection: Set<TabID>?) {
        BrowserPerformance.count(.windowProjections, window: id)
        sidebarSurfaceValues = sidebarSurfaceValues.filter { session.tabID(for: $0.key) != nil }
        sidebarMetadataValues = sidebarMetadataValues.filter { session.tabID(for: $0.key) != nil }
        historyObserver.activateProfile(session.activeProfileID)
        tabSuspension?.selectionDidChange()
        resources?.reconcile()
        if let catalog = session.catalog, catalog != publishedCatalog {
            publishedCatalog = catalog
            onCatalogChange(catalog)
        }
        publishTabOrder()
        SpaceSwipeTrace.interval("RenderChrome") { renderChrome() }
        let selected = session.selectedSurface
        findSession.select(pageCommandSurface())
        renderFind()
        refreshPageZoom()
        renderDownloadFeedback()
        renderDownloads()
        renderArchive()
        if let boostEditor, boostEditor.session.store.profileID != session.activeProfileID
            || (boostEditor.pageHost !== selected?.documentView && boostEditor.pageHost !== peek.presentedSurface?.documentView) {
            boostEditor.close(); self.boostEditor = nil
        }
        renderLibrary()
        let pillSelectionChanged = displayedSpaceID != nil && displayedSpaceID != session.snapshot?.activeSpaceID
        if pillSelectionChanged { sidebar.addressContainer.beginSelectionUpdate() }
        siteControls.render()
        renderSidebarMediaPlayer()
        renderPageHeader()
        extensionControls.render()
        SpaceSwipeTrace.interval("RenderFavorites") {
            if let selection { favorites.applySelection(selection) } else { favorites.render() }
        }
        let selectionChanged = displayedOccurrenceID != session.snapshot?.selectedOccurrenceID
            || displayedSpaceID != session.snapshot?.activeSpaceID
        let preserveAddressDraft = nativePromotion?.surface === selected
            && nativePromotion?.intent.isRevoked == true && addressField.currentEditor() != nil
            && window?.firstResponder === addressField.currentEditor()
        if selectionChanged {
            linkStatus.dismiss()
            capture.cancel()
            let previousSpaceID = displayedSpaceID
            displayedOccurrenceID = session.snapshot?.selectedOccurrenceID
            displayedSpaceID = session.snapshot?.activeSpaceID
            if !preserveAddressDraft {
                let address = BrowserAddressPresentation(surface: selected)
                addressField.setAddress(address.value, from: previousSpaceID,
                                        to: displayedSpaceID, spaces: session.catalog?.spaces ?? [], presentation: address)
            }
        }
        if selected == nil {
            contentCard.emptyStateIsPrivate = isPrivateWindow
            contentCard.emptyStateTitle = isPrivateWindow ? uiText("Private window.") : OrbitShellText.emptySpaceTitle
        }
        let outgoingCapture = SpaceSwipeTrace.interval("RenderOutgoingCaptureRequest") { tabSwitcher.prepareForPresentation(selected) }
        SpaceSwipeTrace.interval("RenderSplitReparent") { renderSplit(retainingPreviousUntil: outgoingCapture, selectionOnly: selection != nil) }
        peek.revealPromotionIfPlaced(in: contentCard)
        rebuildTabStrip(selection: selection)
        if let selected {
            refreshNavigation(for: selected)
        } else {
            if window?.firstResponder !== addressField.currentEditor() {
                addressSecurityObservation.observe(nil, changed: {})
                addressField.refreshAddress("", in: session.snapshot?.activeSpaceID)
            }
            backButton.isEnabled = false
            forwardButton.isEnabled = false
            reloadButton.isEnabled = false
        }
        if pillSelectionChanged { sidebar.addressContainer.endSelectionUpdate() }
        if selectionChanged, !library.isPresented, !palette.isPresented, !preserveAddressDraft, window?.isKeyWindow == true { focusSelectedDocument() }
        renderPeek()
        tabSwitcher.renderSession()
        richTabPreview.reconcile()
        palette.renderContext()
        settingsPreferences?.renderSession(in: self)
        passwordPrompt.render()
        translation.render()
    }

    // MARK: Objective-C entry points (forwarders only)

    func controlTextDidBeginEditing(_ notification: Notification) { recordAddressFieldInput(notification) }
    func controlTextDidChange(_ notification: Notification) { recordAddressFieldInput(notification) }
    func controlTextDidEndEditing(_ notification: Notification) { addressEditingDidEnd(notification) }

    @objc func goBack(_ sender: Any?) { submitInput { $0.navigateBack() } }
    @objc func goForward(_ sender: Any?) { submitInput { $0.navigateForward() } }
    @objc func reloadPage(_ sender: Any?) { submitInput { $0.reload() } }
    @objc func toggleSidebarAction(_ sender: Any?) { submitInput { $0.toggleSidebar() } }
    @objc func navigateToEnteredAddress(_ sender: Any?) { submitEnteredAddress() }
    @objc func resetPageZoom(_ sender: Any?) { resetPageZoomFromControl() }
    @objc func copyAddressFromPill(_ sender: Any?) {
        guard acceptsCommands, let url = (presentedPeekSurface ?? session.selectedSurface)?.currentURL else { return }
        guard BrowserLinkPasteboard.write(BrowserCopyURLCleaner.clean(url)) else { return }
        (sender as? PillCopyLinkButton)?.confirmCopied()
    }

    // MARK: Test and diagnostics accessors

    var displayedAddress: String { addressField.currentEditor()?.string ?? addressField.stringValue }
    var displayedTabTitles: [String] { sidebar.tabTitles }
    var displayedSpaceTitles: [String] { sidebar.spaceTitles }
    var addressControl: NSTextField { addressField }
    var hasPendingNativePromotion: Bool { nativePromotion != nil || promotionsAwaitingAdoption > 0 }
    var isSidebarShown: Bool { isSidebarVisible }
    var displayedEmptyTitle: String? { contentCard.displayedEmptyTitle }
    var displayedZoom: Double? { session.selectedSurface?.pageZoom }
    var zoomControl: NSButton { zoomButton }
}
