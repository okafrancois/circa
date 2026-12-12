import AppKit
import BrowserCore
import Testing
@testable import Orbit

/// No controller, engine, profile, persisted session, visible window, or app activation.
@MainActor
private final class PaletteViewHarness {
    let view = BrowserPaletteView(frame: NSRect(x: 0, y: 0, width: 1024, height: 640))
    let window: NSWindow
    var accepted: [NSEvent.ModifierFlags] = []
    var moves: [Int] = []
    var selected: [Int] = []
    var queries: [String] = []
    var dismissCount = 0

    init() {
        _ = NSApplication.shared
        window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.isHidden = false
        view.onAccept = { [weak self] in self?.accepted.append($0) }
        view.onMove = { [weak self] in self?.moves.append($0) }
        view.onSelect = { [weak self] in self?.selected.append($0) }
        view.onQuery = { [weak self] in self?.queries.append($0) }
        view.onDismiss = { [weak self] in self?.dismissCount += 1 }
        view.layoutSubtreeIfNeeded()
        window.makeFirstResponder(view.input)
    }

    var table: NSTableView { view.scroll.documentView as! NSTableView }
    func editor() throws -> NSTextView { try #require(view.input.currentEditor() as? NSTextView) }
    func render(_ results: [BrowserPaletteResult], selected: Int = 0) {
        view.render(results, selected: selected)
        view.layoutSubtreeIfNeeded()
    }
    func key(_ code: UInt16 = 36, flags: NSEvent.ModifierFlags = [], characters: String = "\r") throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: characters,
                                     charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }
    func close() { window.close() }
}

private func paletteViewResult(_ index: Int, section: BrowserPaletteSection = .history, title: String? = nil) -> BrowserPaletteResult {
    .init(id: "synthetic-\(index)", title: title ?? "Synthetic result \(index)", detail: "result-\(index).test",
          section: section, action: .navigate(URL(string: "https://result-\(index).test/")!))
}

extension NativeWebKitTests {
@Suite("Native palette reusable view", .serialized)
@MainActor
struct NativePaletteViewTests {
    @Test("Only an empty, unscoped new tab displays the monochrome mark")
    func newTabMark() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let result = paletteViewResult(0, section: .tabs)
        let favicon = NSImage(size: NSSize(width: 16, height: 16))
        h.view.favicons[result.id] = favicon
        h.view.isNewTab = true
        h.render([result])
        let mark = try #require(OrbitInterfaceMark.template)
        #expect(mark.isTemplate && h.view.searchIcon.image === mark)
        #expect(h.view.searchIcon.frame.size == NSSize(width: 20, height: 20))
        #expect(h.view.searchIcon.frame.midX == 31)
        h.view.input.stringValue = "result"
        h.render([result])
        #expect(h.view.searchIcon.image === favicon && h.view.searchIcon.contentTintColor == nil)
        #expect(h.view.searchIcon.frame.width == 16)
        h.view.input.stringValue = ""
        h.view.setSiteSearch(.init(name: "Catalog", shortcut: "cat", template: "https://catalog.test/?q=%s"), animated: false)
        h.render([])
        #expect(!h.view.showsInterfaceMark)
        h.view.setSiteSearch(nil, animated: false)
        h.view.isNewTab = false
        h.render([])
        #expect(!h.view.showsInterfaceMark && h.view.searchIcon.image !== mark)
        h.view.isNewTab = true
        h.render([])
        #expect(h.view.searchIcon.image === mark)
    }

    @Test("New tabs use an opaque neutral panel and leave the address palette unchanged", arguments: [false, true])
    func newTabAppearance(dark: Bool) throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        h.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        h.view.isNewTab = true
        h.render([paletteViewResult(0)])
        let cell = try #require(h.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? PaletteResultCell)
        for reduceTransparency in [false, true] {
            h.view.refreshMaterial(reduceTransparency: reduceTransparency)
            #expect(h.view.material.isHidden)
            #expect(cell.iconTile.layer?.backgroundColor == OrbitTokens.Color.State.newTabTile.resolvedCGColor(for: cell.effectiveAppearance))
            #expect(cell.icon.contentTintColor == OrbitTokens.Color.Text.commandBarPrimary)
            #expect(h.view.panel.layer?.backgroundColor == OrbitTokens.Color.Surface.commandBar.resolvedCGColor(for: h.view.effectiveAppearance))
            #expect(cell.background.layer?.backgroundColor == OrbitTokens.Color.State.commandBarRowSelected.resolvedCGColor(for: cell.effectiveAppearance))
        }
        h.view.isNewTab = false
        #expect(!h.view.material.isHidden)
        #expect(h.view.panel.layer?.backgroundColor?.alpha == 0)
        #expect(cell.background.layer?.backgroundColor == h.view.accent.withAlphaComponent(0.12).resolvedCGColor(for: cell.effectiveAppearance))
    }

    @Test("Address placement follows the field and restores centered metrics on the next presentation")
    func addressPlacement() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let field = NSView(frame: NSRect(x: 8, y: 44, width: 164, height: 32))
        h.view.addSubview(field)
        h.view.anchor = field
        h.render((0..<5).map { paletteViewResult($0) })
        #expect(h.view.panel.frame == NSRect(x: 8, y: 44, width: 350, height: 310))
        #expect(h.view.infoButton.isHidden && h.view.divider.isHidden)
        h.view.anchor = nil
        h.render([])
        #expect(h.view.panel.frame == BrowserPaletteView.panelFrame(in: h.view.bounds.size, resultCount: 0))
        #expect(!h.view.infoButton.isHidden && !h.view.divider.isHidden)
    }

    @Test("The compact site search hint fits a long engine name by narrowing the input")
    func compactSiteSearchHint() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let field = NSView(frame: NSRect(x: 8, y: 44, width: 164, height: 32))
        h.view.addSubview(field)
        h.view.anchor = field
        h.render([])
        let panelFrame = h.view.panel.frame
        let inputWidth = h.view.input.frame.width
        let site = BrowserSiteSearch(name: "International Catalog", shortcut: "catalog",
                                     template: "https://catalog.test/?q=%s")
        h.view.siteSearchHint = site
        h.render([])
        let hint = h.view.siteHint
        let cell = try #require(hint.cell)
        #expect(!hint.isHidden && hint.stringValue == uiFormat("Search %@", site.name))
        #expect(cell.drawingRect(forBounds: hint.bounds).width >= hint.attributedStringValue.size().width)
        #expect(hint.frame.minX > h.view.input.frame.maxX)
        #expect(hint.frame.maxX < h.view.panel.bounds.maxX)
        #expect(h.view.input.frame.width > 0 && h.view.input.frame.width < inputWidth)
        #expect(h.view.panel.frame == panelFrame)
    }

    @Test("Extension rows keep the puzzle symbol separate from the named icon chip across reuse")
    func extensionChip() throws {
        let h = PaletteViewHarness(); defer { h.close() }
        let image = NSImage(size: NSSize(width: 16, height: 16))
        let row = BrowserPaletteResult(id: "extension", title: uiFormat("Extension · %@", "Fixture"), detail: "",
            section: .commands, action: .extensionAction("fixture"), searchAliases: "Fixture")
        h.view.favicons[row.id] = image
        h.render([row])
        let cell = try #require(h.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? PaletteResultCell)
        cell.layoutSubtreeIfNeeded()
        #expect(cell.titleLabel.stringValue == uiText("Extension"))
        #expect(cell.extensionNameLabel.stringValue == "Fixture")
        #expect(cell.extensionIcon.image === image)
        #expect(cell.icon.image !== image)
        #expect(!cell.extensionChip.isHidden)
        #expect(cell.extensionChip.frame.minX > cell.titleLabel.frame.maxX)
        #expect(cell.extensionChip.frame.maxX <= cell.bounds.width)
        let count = cell.configurationCount
        h.render([row])
        #expect(cell.configurationCount == count)
        cell.configure(result: paletteViewResult(1), image: nil, usesFavicon: false)
        #expect(cell.extensionChip.isHidden && cell.extensionNameLabel.isHidden && cell.extensionIcon.isHidden)
    }

    @Test("Unchanged presentation and selection do not reconfigure cells; one icon changes one row")
    func presentationDiff() throws {
        let h = PaletteViewHarness(); defer { h.close() }
        let rows = (0..<40).map { paletteViewResult($0) }
        h.render(rows)
        let cells = (0..<h.table.numberOfRows).compactMap { h.table.view(atColumn: 0, row: $0, makeIfNecessary: false) as? PaletteResultCell }
        let before = cells.map(\.configurationCount)
        for _ in 0..<10 { h.render(rows) }
        #expect(cells.map(\.configurationCount) == before)
        h.view.updateSelection(1)
        #expect(cells.map(\.configurationCount) == before)
        h.view.favicons[rows[0].id] = NSImage(size: NSSize(width: 16, height: 16))
        h.render(rows, selected: 1)
        #expect(zip(cells, before).reduce(0) { $0 + $1.0.configurationCount - $1.1 } == 1)
    }

    @Test("Measured header and compact result geometry keep material selection and real 16 point favicons")
    func measuredDailyGeometry() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let favicon = NSImage(size: NSSize(width: 16, height: 16))
        h.view.input.stringValue = "result"
        #expect(h.view.accent == NSColor.controlAccentColor)
        h.view.favicons = ["synthetic-0": favicon]
        h.render([paletteViewResult(0, section: .tabs)])
        let cell = try #require(h.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? PaletteResultCell)
        cell.layoutSubtreeIfNeeded()
        #expect(h.view.input.frame.minX == 52)
        #expect(h.view.searchIcon.frame.midX == 31)
        #expect(h.view.divider.frame.minX == 10)
        #expect(h.view.panel.bounds.height - h.view.divider.frame.minY == 64)
        #expect(cell.iconTile.frame.size == NSSize(width: 24, height: 24))
        #expect(cell.icon.frame.size == NSSize(width: 16, height: 16))
        #expect(cell.titleLabel.frame.midY == cell.detailLabel.frame.midY)
        #expect(cell.titleLabel.frame.maxX < cell.detailLabel.frame.minX)
        #expect(cell.detailLabel.stringValue == "— result-0.test")
        #expect(cell.actionLabel.stringValue == "Switch to Tab" && !cell.actionLabel.isHidden)
        #expect(cell.titleLabel.textColor == cell.actionLabel.textColor)
        #expect(cell.background.layer?.backgroundColor == NSColor.controlAccentColor.withAlphaComponent(0.12).resolvedCGColor(for: cell.effectiveAppearance))
        #expect(cell.icon.contentTintColor == nil)
        for size in [NSSize(width: 1024, height: 640), NSSize(width: 1512, height: 949)] {
            let panel = BrowserPaletteView.panelFrame(in: size)
            #expect(panel.width == 765 && panel.midX == size.width / 2)
            #expect(panel.minY == size.height / 2 - 168.5)
        }
    }

    @Test("Accessibility switches an existing panel and selected rows to opaque fills", arguments: [false, true])
    func materialFallback(isDark: Bool) throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        h.window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        h.view.refreshMaterial(reduceTransparency: false)
        h.render([paletteViewResult(0)])
        let cell = try #require(h.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? PaletteResultCell)
        let material = h.view.material
        #expect(material.effect.blendingMode == .withinWindow && material.effect.state == .active)
        #expect(material.superview === h.view.panel && h.view.panel.subviews.first === material)
        #expect(material.frame == h.view.panel.bounds && material.layer?.masksToBounds == true)
        #expect(material.hitTest(NSPoint(x: 20, y: 20)) == nil)
        #expect(!material.effect.isHidden && h.view.panel.layer?.backgroundColor?.alpha == 0)
        #expect(cell.background.layer?.backgroundColor?.alpha == 0.12)
        h.view.refreshMaterial(reduceTransparency: true)
        #expect(material.effect.isHidden && !h.view.usesMaterial)
        #expect(material.style.tintOpacity == 1)
        #expect(cell.background.layer?.backgroundColor == h.view.accent.withAlphaComponent(0.12).resolvedCGColor(for: cell.effectiveAppearance))
        h.view.refreshMaterial(reduceTransparency: false)
        #expect(!material.effect.isHidden && h.view.usesMaterial)
        #expect(cell.background.layer?.backgroundColor?.alpha == 0.12)
        #expect(h.table.view(atColumn: 0, row: 0, makeIfNecessary: false) === cell)
    }

    @Test("Tab actions stay visible off selection; plain navigation has no fabricated Open action")
    func actionAffordances() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let rows = [paletteViewResult(0, section: .tabs), paletteViewResult(1, section: .tabs), paletteViewResult(2)]
        h.render(rows)
        let tab = try #require(h.table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? PaletteResultCell)
        let page = try #require(h.table.view(atColumn: 0, row: 2, makeIfNecessary: true) as? PaletteResultCell)
        #expect(!tab.actionLabel.isHidden && !tab.accessory.isHidden && !tab.actionIcon.isHidden)
        #expect(tab.actionLabel.stringValue == "Switch to Tab")
        #expect(tab.detailLabel.stringValue.isEmpty)
        #expect(page.actionLabel.isHidden && page.accessory.isHidden)
        h.view.input.stringValue = "result"
        h.render(rows, selected: 2)
        page.layoutSubtreeIfNeeded()
        #expect(page.detailLabel.stringValue == "— result-2.test")
        #expect(page.actionLabel.isHidden && page.accessory.isHidden)
        #expect(page.titleLabel.frame.maxX < page.detailLabel.frame.minX)
        #expect(page.background.frame.height == 46)
        // Returning to the empty draft updates existing cells synchronously.
        h.view.input.stringValue = ""
        h.render(rows)
        #expect(tab.detailLabel.stringValue.isEmpty && page.detailLabel.stringValue.isEmpty)
    }

    @Test("Selection wins over hover and reused results cannot inherit a stale hover fill")
    func hoverReuse() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        h.render([paletteViewResult(0), paletteViewResult(1)])
        let cell = try #require(h.table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? PaletteResultCell)
        let event = try h.key()
        cell.mouseEntered(with: event)
        #expect(cell.background.layer?.backgroundColor == OrbitTokens.Color.State.commandBarRowHover.resolvedCGColor(for: cell.effectiveAppearance))
        h.view.updateSelection(1)
        #expect(cell.background.layer?.backgroundColor == NSColor.controlAccentColor.withAlphaComponent(0.12).resolvedCGColor(for: cell.effectiveAppearance))
        h.render([paletteViewResult(0), paletteViewResult(3)])
        #expect(cell.background.layer?.backgroundColor == NSColor.clear.resolvedCGColor(for: cell.effectiveAppearance))
    }

    @Test("Native rows expose selection and section semantics while the input keeps its field editor")
    func sectionsSelectionAndFocus() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let editor = try h.editor()
        h.render([paletteViewResult(0, section: .tabs), paletteViewResult(1, section: .history), paletteViewResult(2)])
        #expect(h.table.numberOfRows == 3)
        #expect(h.table.selectedRow == 0)
        #expect(h.table.style == .plain)
        #expect(h.table.rect(ofRow: 0).minY == 0)
        #expect(h.table.rect(ofRow: 0).height == OrbitTokens.Metrics.CommandBar.rowPitch)
        #expect(!h.table.acceptsFirstResponder)
        #expect(!h.view.tableView(h.table, isGroupRow: 1))
        #expect(h.view.tableView(h.table, shouldSelectRow: 1))
        #expect(h.table.rowView(atRow: 0, makeIfNecessary: true)?.accessibilityRole() == .row)
        #expect(h.table.rowView(atRow: 1, makeIfNecessary: true)?.accessibilityRole() == .row)
        h.view.updateSelection(2)
        #expect(h.table.selectedRow == 2)
        let row = try #require(h.table.rowView(atRow: 2, makeIfNecessary: true))
        #expect(row.accessibilityIdentifier() == "palette-result-2")
        #expect(row.accessibilityLabel() == "Synthetic result 2, History, result-2.test")
        #expect(row.isSelected)
        #expect(h.window.firstResponder === editor)
        #expect(!h.window.isVisible && !h.window.isKeyWindow)
        h.render([])
        #expect(h.table.numberOfRows == 0 && h.table.selectedRow == -1)
        #expect(h.window.firstResponder === editor)
    }

    @Test("Accessibility announces selection immediately and debounces asynchronous result counts")
    func announcementDebounce() async throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        var announcements: [String] = []
        h.view.onAccessibilityAnnouncement = { announcements.append($0) }
        h.render((0..<3).map { paletteViewResult($0) })
        #expect(announcements.count == 1 && announcements[0].contains("Synthetic result 0"))
        h.render((0..<4).map { paletteViewResult($0) })
        h.render((0..<5).map { paletteViewResult($0) })
        #expect(announcements.count == 1)
        await h.view.waitForAccessibilityAnnouncements()
        #expect(announcements == ["Synthetic result 0, History, result-0.test, 1 of 3", "5 results"])
        h.render((0..<6).map { paletteViewResult($0) })
        h.view.updateSelection(1)
        #expect(announcements.last?.contains("Synthetic result 1") == true)
        let count = announcements.count
        await h.view.waitForAccessibilityAnnouncements()
        #expect(announcements.count == count)
        h.render([])
        await h.view.waitForAccessibilityAnnouncements()
        #expect(announcements.last == "0 results")
    }

    @Test("Query rendering preserves materialized cells and predecoded image identities")
    func cellsAndIconsAreReused() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let icon = NSImage(size: NSSize(width: 16, height: 16))
        h.view.favicons = ["synthetic-0": icon]
        h.render((0..<5).map { paletteViewResult($0) })
        let cell = try #require(h.table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let row = try #require(h.table.rowView(atRow: 0, makeIfNecessary: true))
        let imageView = try #require(cell.subviews.compactMap { $0 as? NSImageView }.first)
        #expect(imageView.image === icon)
        h.render((0..<5).map { paletteViewResult($0, title: "Updated result \($0)") }, selected: 1)
        #expect(h.table.view(atColumn: 0, row: 0, makeIfNecessary: true) === cell)
        #expect(h.table.rowView(atRow: 0, makeIfNecessary: true) === row)
        #expect(imageView.image === icon)
        #expect(row.accessibilityLabel()?.contains("Updated result 0") == true)
        #expect(cell.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Updated result 0" })
        h.render((0..<4).map { paletteViewResult($0) })
        #expect(h.table.view(atColumn: 0, row: 0, makeIfNecessary: true) === cell)
        #expect(h.table.rowView(atRow: 0, makeIfNecessary: true) === row)
        h.view.favicons = [:]
        h.render((0..<5).map { paletteViewResult($0) })
        #expect(imageView.image !== icon)
        #expect(imageView.image != nil && imageView.contentTintColor != nil)
    }

    @Test("Prepared offscreen rows refresh their text, icons and accessibility labels before scrolling")
    func preparedOffscreenRows() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        h.render((0..<40).map { paletteViewResult($0) })
        let rowIndex = 8
        let cell = try #require(h.table.view(atColumn: 0, row: rowIndex, makeIfNecessary: true))
        _ = h.table.rowView(atRow: rowIndex, makeIfNecessary: true)
        h.render((0..<40).map { paletteViewResult($0, title: "Replacement \($0)") })
        h.view.updateSelection(rowIndex)
        h.view.layoutSubtreeIfNeeded()
        let row = try #require(h.table.rowView(atRow: rowIndex, makeIfNecessary: true))
        let currentCell = try #require(h.table.view(atColumn: 0, row: rowIndex, makeIfNecessary: true))
        #expect(currentCell === cell)
        #expect(row.accessibilityLabel()?.contains("Replacement 8") == true)
        #expect(currentCell.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Replacement 8" })
    }

    @Test("Mouse and accessibility activation use compact result indices without moving focus")
    func rowActivation() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let editor = try h.editor()
        h.render([paletteViewResult(0, section: .tabs), paletteViewResult(1), paletteViewResult(2)])
        let row = try #require(h.table.rowView(atRow: 1, makeIfNecessary: true))
        #expect(row.accessibilityPerformPress())
        #expect(h.selected == [1])
        #expect(h.table.selectedRow == 1)
        #expect(h.window.firstResponder === editor)
        let rect = h.table.rect(ofRow: 2)
        let location = h.table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
                                                   windowNumber: h.window.windowNumber, context: nil, eventNumber: 1,
                                                   clickCount: 1, pressure: 1))
        h.table.mouseDown(with: click)
        #expect(h.selected == [1, 2])
        #expect(h.table.selectedRow == 2)
        #expect(h.window.firstResponder === editor)
        #expect(!h.window.isVisible)
    }

    @Test("Actual Return, Option-Return and Control-Return events use field-editor commands without newlines")
    func fieldEditorReturnEvents() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let editor = try h.editor()
        for flags: NSEvent.ModifierFlags in [[], .option, .control] {
            editor.string = "synthetic query"
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            let previous = h.accepted.count
            editor.keyDown(with: try h.key(flags: flags, characters: flags.contains(.control) ? "\n" : "\r"))
            #expect(h.accepted.count == previous + 1)
            #expect(h.accepted.last?.intersection([.command, .option, .control]) == flags)
            #expect(editor.string == "synthetic query")
            #expect(h.window.firstResponder === editor)
        }
        #expect(!h.window.isVisible && !h.window.isKeyWindow)
    }

    @Test("Real Command-Return reaches the window key-equivalent path and preserves modifier flags")
    func commandReturnEvent() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let editor = try h.editor()
        editor.string = "synthetic query"
        let flags: NSEvent.ModifierFlags = [.command, .shift]
        #expect(h.window.performKeyEquivalent(with: try h.key(flags: flags)))
        #expect(h.accepted.count == 1)
        #expect(h.accepted.last?.intersection([.command, .shift]) == flags)
        #expect(editor.string == "synthetic query")
        #expect(h.window.firstResponder === editor)
        // The control also handles a directly delivered event and keypad Enter.
        h.view.input.keyDown(with: try h.key(76, flags: .command, characters: "\u{3}"))
        #expect(h.accepted.count == 2 && h.accepted.last?.contains(.command) == true)
        #expect(editor.string == "synthetic query")
    }

    @Test("Arrow, Tab, Backtab and Escape NSEvents are routed from the active editor")
    func editorNavigationEvents() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let editor = try h.editor()
        editor.keyDown(with: try h.key(125, characters: "\u{f701}"))
        editor.keyDown(with: try h.key(126, characters: "\u{f700}"))
        editor.keyDown(with: try h.key(48, characters: "\t"))
        editor.keyDown(with: try h.key(48, flags: .shift, characters: "\u{19}"))
        #expect(h.moves == [1, -1, 1, -1])
        editor.keyDown(with: try h.key(53, characters: "\u{1b}"))
        #expect(h.dismissCount == 1)
        #expect(h.window.firstResponder === editor)
    }

    @Test("Marked text declines Return variants and key equivalents until the composition is committed")
    func compositionSafety() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let editor = try h.editor()
        editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())
        for selector in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
                         #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.moveDown(_:)),
                         #selector(NSResponder.cancelOperation(_:))] {
            #expect(!h.view.control(h.view.input, textView: editor, doCommandBy: selector))
        }
        #expect(!h.view.performKeyEquivalent(with: try h.key(flags: .command)))
        h.view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: h.view.input))
        #expect(h.accepted.isEmpty && h.moves.isEmpty && h.dismissCount == 0 && h.queries.isEmpty)
        #expect(editor.hasMarkedText())
        editor.unmarkText()
        #expect(h.window.performKeyEquivalent(with: try h.key(flags: .command)))
        #expect(h.accepted.count == 1)
    }

    @Test("Filtering keeps the input position stable, fits short lists and scrolls long lists")
    func fixedGeometryAndScrolling() {
        let h = PaletteViewHarness()
        defer { h.close() }
        h.render((0..<40).map { paletteViewResult($0) }, selected: 39)
        let frame = h.view.panel.frame
        #expect(h.table.selectedRow == 39)
        #expect(h.table.visibleRect.intersects(h.table.rect(ofRow: 39)))
        h.render([paletteViewResult(0)])
        #expect(h.view.panel.frame.minY == frame.minY && h.view.panel.frame.width == frame.width)
        #expect(h.view.panel.frame.height == BrowserPaletteView.panelFrame(in: h.view.bounds.size, resultCount: 1).height)
        let m = OrbitTokens.Metrics.CommandBar.self
        #expect(frame.width == m.width && frame.minY == m.top)
        #expect(frame.height == m.searchRowHeight + m.firstRowGap + 5 * m.rowPitch - (m.rowPitch - m.rowHeight) + m.bottomPadding)
    }

    @Test("Header tracks selection and scoped transitions bounce without animating ordinary input")
    func selectedHeaderAndScope() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        h.view.input.stringValue = "result"
        h.render([paletteViewResult(0, section: .history), paletteViewResult(1, section: .search)])
        #expect(h.view.inputSymbol == "clock" && !h.view.infoButton.isHidden)
        h.view.updateSelection(1)
        #expect(h.view.inputSymbol == "magnifyingglass")
        let search = BrowserPaletteResult(id: "search", title: "result", detail: "", section: .search,
            action: .navigate(URL(string: "https://example.org/search?q=result")!))
        let searchCell = PaletteResultCell()
        searchCell.configure(result: search, image: nil, usesFavicon: false)
        #expect(searchCell.detailLabel.stringValue.isEmpty)
        #expect(h.view.panel.layer?.animation(forKey: "palette.scoped-search") == nil)
        h.view.setSiteSearch(BrowserPaletteSiteSearch.matching("youtube"), animated: true)
        h.render([])
        #expect(h.view.scopeLabel.stringValue == "YouTube" && !h.view.scopeLabel.isHidden)
        #expect(h.view.input.frame.minX > h.view.scopeLabel.frame.maxX)
        #expect(h.view.infoButton.isHidden)
        #expect(h.view.input.placeholderAttributedString?.string == "Search YouTube")
        let spring = BrowserPaletteView.scopedSearchSpring
        #expect(spring.response == 0.7 && spring.dampingFraction == 0.9)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let animation = try #require(h.view.panel.layer?.animation(forKey: "palette.scoped-search") as? CASpringAnimation)
            #expect(animation.stiffness == spring.stiffness && animation.damping == spring.damping)
            #expect(animation.duration == animation.settlingDuration)
        }
        h.view.isHidden = true
        #expect(h.view.panel.layer?.animation(forKey: "palette.scoped-search") == nil)
        h.view.setSiteSearch(nil, animated: false)
        #expect(h.view.scopeLabel.isHidden)
    }

    @Test("URL completion selects only the suffix and leaves navigation authority on the result")
    func urlCompletion() throws {
        let h = PaletteViewHarness()
        defer { h.close() }
        let editor = try h.editor()
        h.view.input.stringValue = "exam"
        editor.string = "exam"
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        let result = BrowserPaletteResult(id: "page", title: "Example", detail: "example.org/guide", section: .history,
            action: .navigate(URL(string: "https://example.org/guide")!))
        h.view.completeURL(for: result, draft: "exam")
        #expect(editor.string == "example.org/guide")
        #expect(editor.selectedRange() == NSRange(location: 4, length: 13))
        #expect(result.url?.absoluteString == "https://example.org/guide")
    }

    @Test("Warm synchronous render plus layout stays below 8 ms at p95 across filtering and sections")
    func renderAndLayoutLatency() {
        let h = PaletteViewHarness()
        defer { h.close() }
        // Prepare synthetic queries outside the measured view-only interval.
        let batches = (0..<120).map { iteration in
            let count = [40, 28, 12, 5, 1, 0][iteration % 6]
            return (0..<count).map { index in
                paletteViewResult(index, section: index < 3 ? .tabs : .history,
                                  title: "Synthetic query \(iteration), result \(index)")
            }
        }
        for batch in batches.prefix(12) { h.render(batch) }
        let clock = ContinuousClock()
        var durations: [Double] = []
        durations.reserveCapacity(batches.count)
        for batch in batches {
            let start = clock.now
            h.render(batch)
            let duration = start.duration(to: clock.now)
            durations.append(Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15)
        }
        durations.sort()
        let p95 = durations[Int(ceil(Double(durations.count) * 0.95)) - 1]
        #if DEBUG
        let configuration = "debug"
        #else
        let configuration = "release"
        #endif
        print("PALETTE_VIEW_BENCH render_layout_p95_ms=\(p95) samples=\(durations.count) rows=0...40 hidden=true configuration=\(configuration)")
        #expect(p95 < 8)
        #expect(!h.window.isVisible && !h.window.isKeyWindow)
    }
}
}
