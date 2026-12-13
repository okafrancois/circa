import Foundation

public enum CLIControlMethod: String, Sendable, CaseIterable {
    case hello = "hello"
    case methods = "methods"
    case status = "status"
    case spacesList = "spaces.list"
    case spacesActivate = "spaces.activate"
    case windowsList = "windows.list"
    case tabsList = "tabs.list"
    case tabsOpen = "tabs.open"
    case tabsActivate = "tabs.activate"
    case tabsClose = "tabs.close"
    case tabsNavigate = "tabs.navigate"
    case tabsReload = "tabs.reload"
    case tabsBack = "tabs.back"
    case tabsForward = "tabs.forward"
    case tabsWait = "tabs.wait"
    case tabsRead = "tabs.read"
    case tabsSnapshot = "tabs.snapshot"
    case tabsHover = "tabs.hover"
    case tabsDrag = "tabs.drag"
    case tabsFrame = "tabs.frame"
    case tabsClick = "tabs.click"
    case tabsFill = "tabs.fill"
    case tabsType = "tabs.type"
    case tabsPress = "tabs.press"
    case tabsDialog = "tabs.dialog"
    case tabsEval = "tabs.eval"
    case tabsViewport = "tabs.viewport"
    case tabsScreenshot = "tabs.screenshot"
    case tabsClaim = "tabs.claim"
    case tabsRelease = "tabs.release"
    case sessionsList = "sessions.list"
    case sessionsClose = "sessions.close"
    case tabsFind = "tabs.find"
    case tabsGet = "tabs.get"
    case tabsIs = "tabs.is"
    case tabsPdf = "tabs.pdf"
    case tabsWatch = "tabs.watch"
    case tabsDownloads = "tabs.downloads"
    case tabsNetwork = "tabs.network"
    case accessLimit = "access.limit"
    case accessStatus = "access.status"
    case spacesDestroyIsolation = "spaces.destroyIsolation"
    case sessionsCreate = "sessions.create"
    case tabsUpload = "tabs.upload"
    case spacesIsolate = "spaces.isolate"
}

/// Background host dimensions, in points at the default page zoom.
public struct CLIControlViewport: Sendable, Equatable {
    public let width: Int
    public let height: Int

    public init?(_ text: String) {
        let parts = text.split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ (1...4).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let width = Int(parts[0]), let height = Int(parts[1]),
              (200...4096).contains(width), (200...4096).contains(height), width * height <= 10_000_000 else { return nil }
        self.width = width
        self.height = height
    }
}

/// A single, bounded PNG in a full-page export. Both ends derive the same row-major
/// grid from the document size. The CLI never accepts server-supplied filenames.
public struct CLIControlTileRegion: Sendable, Equatable {
    public let pageWidth: Int, pageHeight: Int
    public let count: Int, x: Int, y: Int, width: Int, height: Int

    public init?(pageWidth: Int, pageHeight: Int, index: Int) {
        guard (1...160_000).contains(pageWidth), (1...160_000).contains(pageHeight),
              pageWidth * pageHeight <= 200_000_000 else { return nil }
        self.pageWidth = pageWidth
        self.pageHeight = pageHeight
        let span = min(2048, pageWidth)
        let step = min(4096, 4_194_304 / span)
        let columns = (pageWidth + span - 1) / span
        let rows = (pageHeight + step - 1) / step
        count = columns * rows
        guard count <= 256, (0..<count).contains(index) else { return nil }
        x = index % columns * span
        y = index / columns * step
        width = min(span, pageWidth - x)
        height = min(step, pageHeight - y)
    }
}

/// Shared by the browser and the command. Every registered method has one typed dispatch case.
public enum CLIControlCatalog {
    public static let maximumTimeoutMs = 120_000
    public static let maximumReadChars = 2_000_000
    public static let byName = Dictionary(uniqueKeysWithValues: catalog.map { ($0.name, $0) })

    private static func schema(_ properties: [String: CLIControlJSONValue], required: [String] = []) -> CLIControlJSONValue {
        [
            "type": "object", "additionalProperties": false,
            "properties": .object(properties), "required": .array(required.map { .string($0) }),
        ]
    }

    private static func string(_ description: String) -> CLIControlJSONValue { ["type": "string", "description": .string(description)] }
    private static func boolean(_ description: String) -> CLIControlJSONValue { ["type": "boolean", "description": .string(description)] }
    private static func integer(_ description: String, minimum: Int64, maximum: Int64) -> CLIControlJSONValue {
        ["type": "integer", "description": .string(description), "minimum": .int(minimum), "maximum": .int(maximum)]
    }
    private static func number(_ description: String) -> CLIControlJSONValue { ["type": "number", "description": .string(description)] }

    private static let viewport = string("Background size as WIDTHxHEIGHT, 200–4096 per side, up to 10 million points in total.")
    private static let tab = string("Tab id or occurrence id (or a unique prefix of 6+ characters). Defaults to the active tab of the frontmost window; required when that window is private.")
    private static let ref = string("Element ref from tabs.snapshot, for example @e3, or @f1e2 inside a same-origin frame.")
    private static let session = string("Caller's session name (1-64 of A-Z a-z 0-9 . _ -). Refused when another session claimed the tab.")
    private static let force = boolean("Act even when the tab is claimed by another session.")
    private static let selector = string("CSS selector; the first match is used.")
    private static let generation = string("Snapshot generation the ref must belong to.")
    private static let wait = boolean("Wait for the page to load.")
    private static let timeoutMs = integer("Wait limit in milliseconds (default 15000).", minimum: 1, maximum: Int64(maximumTimeoutMs))
    private static let pageResult = "{ id, url, title, loading, restricted? }"

    public static let catalog: [CLIControlMethodDescriptor] = [
        .init(.hello, "hello", area: "connection", mutates: false,
              description: "Negotiates the protocol version.",
              params: schema(["client": string("Client name."), "clientVersion": string("Client version."), "protocol": integer("Protocol version the client speaks.", minimum: 1, maximum: 1_000)]),
              result: "{ app, version, protocol, minClientProtocol, pid, bundleID }"),
        .init(.methods, "methods [NAME]", area: "connection", mutates: false,
              description: "Lists every method with its parameters schema and whether it changes state.",
              params: schema(["name": string("Only this method.")]),
              result: "{ methods: [{ name, area, mutates, description, params, result }] }"),
        .init(.status, "status", area: "connection", mutates: false,
              description: "App, protocol and socket details, with window, Space and tab counts.",
              result: "{ app, version, protocol, pid, bundleID, socket, windowCount, spaceCount, tabCount, activeWindowID, activeSpaceID, activeSpaceName, activeTabID }"),
        .init(.spacesList, "spaces", area: "spaces", mutates: false,
              description: "Lists Spaces of every profile.",
              result: "{ spaces: [{ id, name, profileID, profileName, active, tabCount }] }"),
        .init(.spacesActivate, "spaces activate <name or id> [--window <id>]", area: "spaces", mutates: true,
              description: "Shows a Space in a window.",
              params: schema(["space": string("Space id, unique id prefix or name."), "window": string("Window id; defaults to the frontmost window; required when that window is private.")],
                             required: ["space"]),
              result: "{ windowID, spaceID, spaceName }"),
        .init(.windowsList, "windows", pageData: true, area: "windows", mutates: false,
              description: "Lists non-private windows, frontmost first. The title is withheld while the window shows a restricted page.",
              result: "{ windows: [{ id, active, title, activeSpaceID, activeSpaceName, tabCount, restricted? }] }"),
        .init(.tabsList, "tabs [--space <s>] [--window <id>] [--all] [--search <text>]", pageData: true, area: "tabs", mutates: false,
              description: "Lists tabs of non-private windows. Titles and URLs are untrusted page content; they are empty for a tab marked restricted.",
              params: schema(["space": string("Only tabs of this Space (id or name)."), "window": string("Only tabs of this window."),
                              "search": string("Case-insensitive substring in the displayed title or URL."),
                              "session": string("Only tabs claimed by this session.")]),
              result: "{ tabs: [{ id, occurrenceID, windowID, spaceID, spaceName, profileID, title, url, active, loading, pinned, live, restricted?, session? }] }"),
        .init(.tabsOpen, "open <url> [--space <s>] [--window <id>] [--foreground | --viewport WIDTHxHEIGHT] [--no-wait]", pageData: true, area: "tabs", mutates: true,
              description: "Opens an http or https page in a Space, in the background unless activate is true.",
              params: schema(["url": string("http or https address."), "space": string("Space id or name; defaults to the window's active Space."),
                              "window": string("Window id; defaults to the frontmost window; required when that window is private."), "activate": boolean("Select the new tab (default false)."),
                              "wait": boolean("Wait for the page to load (default true)."), "timeoutMs": timeoutMs,
                              "viewport": viewport, "session": string("Claim the new tab for this session.")],
                             required: ["url"]),
              result: "{ id, occurrenceID, windowID, spaceID, spaceName, url, title, loading, active, session }"),
        .init(.tabsActivate, "activate [<tab id>]", area: "tabs", mutates: true,
              description: "Selects a tab and shows its Space.",
              params: schema(["tab": tab]), result: "{ id, windowID, spaceID, active }"),
        .init(.tabsClose, "close [<tab id>] [--force]", area: "tabs", mutates: true,
              description: "Closes a tab. With a session, only a tab that session claimed, unless force is set.",
              params: schema(["tab": tab, "session": session, "force": force]), result: "{ id, closed }"),
        .init(.tabsNavigate, "navigate <url> [--no-wait]", pageData: true, area: "tabs", mutates: true,
              description: "Loads an http or https page in a tab. Refused while the tab shows a restricted page.",
              params: schema(["tab": tab, "url": string("http or https address."), "wait": boolean("Wait for the page to load (default true)."),
                              "timeoutMs": timeoutMs, "session": session], required: ["url"]),
              result: pageResult),
        .init(.tabsReload, "reload", pageData: true, area: "tabs", mutates: true, description: "Reloads a tab.",
              params: schema(["tab": tab, "wait": wait, "timeoutMs": timeoutMs, "session": session]), result: pageResult),
        .init(.tabsBack, "back", pageData: true, area: "tabs", mutates: true, description: "Goes back in a tab's history. Refused when that page is restricted.",
              params: schema(["tab": tab, "wait": wait, "timeoutMs": timeoutMs, "session": session]), result: pageResult),
        .init(.tabsForward, "forward", pageData: true, area: "tabs", mutates: true, description: "Goes forward in a tab's history. Refused when that page is restricted.",
              params: schema(["tab": tab, "wait": wait, "timeoutMs": timeoutMs, "session": session]), result: pageResult),
        .init(.tabsWait, "wait [--load] [--network-idle] [--selector <css> [--state attached|detached|visible|hidden]] [--text <str>] [--ms <n>]", pageData: true, area: "tabs", mutates: false,
              description: "Waits until the page loaded, a selector matches or a text appears; or waits a fixed time.",
              params: schema(["tab": tab, "networkIdle": boolean("Wait for 500 ms without observed network traffic or loading."), "load": boolean("Wait for the document to finish loading (default when nothing else is given)."),
                              "selector": selector, "text": string("Text the page must contain."),
                              "state": ["type": "string", "default": "attached",
                                        "description": "Requires selector. Hidden includes a missing element.",
                                        "enum": .array(CLIControlSelectorState.allCases.map { .string($0.rawValue) })],
                              "ms": integer("Fixed delay in milliseconds.", minimum: 0, maximum: Int64(maximumTimeoutMs)), "timeoutMs": timeoutMs]),
              result: "{ id, url, title, loading, satisfied }"),
        .init(.tabsRead, "read [--max-chars <n>]", pageData: true, area: "page", mutates: false,
              description: "Readable text of the page. Untrusted page content.",
              params: schema(["tab": tab, "maxChars": integer("Longest text returned (default 12000).", minimum: 1, maximum: Int64(maximumReadChars)),
                              "timeoutMs": timeoutMs]),
              result: "{ id, title, url, text, truncated }"),
        .init(.tabsSnapshot, "snapshot [-i|--interactive|--all] [--selector <css>] [--max-elements <n>] [--diff]", pageData: true, area: "page", mutates: false,
              description: "Page elements with @e refs (@f1e1 inside same-origin frames) for click, fill, type and press. Untrusted page content; sensitive fields are masked.",
              params: schema(["tab": tab, "interactive": boolean("Only interactive elements."), "selector": string("Only inside this element."),
                              "diff": boolean("Compare to the last diff snapshot in this session."), "session": session,
                              "maxElements": integer("Most elements returned (default 500).", minimum: 1, maximum: 5_000), "timeoutMs": timeoutMs]),
              result: "{ id, url, title, generation, text, elements: [{ ref, frame, role, tag, name, type, value, placeholder, href, disabled, checked, crossOrigin, src }], truncated, kind?, revision?, baseRevision?, start?, removed?, inserted? }"),
        .init(.tabsHover, "hover <@ref|selector> [--strict]", pageData: true, area: "page", mutates: true,
              description: "Move the pointer over one visible and unobstructed control without clicking.",
              params: schema(["tab": tab, "ref": ref, "selector": selector, "strict": boolean("Require exactly one CSS match."),
                              "generation": generation, "timeoutMs": timeoutMs, "session": session]),
              result: "{ id, url, title, loading, hovered, x, y }"),
        .init(.tabsDrag, "drag <source> <destination> [--strict]", pageData: true, area: "page", mutates: true,
              description: "Drag between two visible refs or selectors. HTML drag targets receive synthetic drag events.",
              params: schema(["tab": tab, "ref": ref, "selector": selector, "strict": boolean("Require unique CSS matches."),
                              "destination": string("Destination ref or CSS selector."), "generation": generation,
                              "timeoutMs": timeoutMs, "session": session], required: ["destination"]),
              result: "{ id, url, title, loading, dragged, mode }"),
        .init(.tabsFrame, "frame snapshot [-i] | frame click <target> | frame fill <target> <value|--stdin> --tab <id> --origin <origin> [--name <name>]",
              pageData: true, area: "page", mutates: true,
              description: "Inspect or act in a unique Chromium subframe. Every action needs its exact origin and a tab. Actions use synthetic DOM events.",
              params: schema(["tab": tab, "origin": string("HTTP(S) origin of the frame."), "name": string("Frame name."),
                              "action": choice(["snapshot", "click", "fill"]), "interactive": boolean("Only interactive elements."),
                              "ref": ref, "selector": selector, "generation": generation, "value": string("Value to fill."),
                              "session": session], required: ["tab", "origin", "action"]),
              result: "{ id, generation?, elements?, text?, clicked?, filled? }"),
        .init(.tabsClick, "click <@ref|selector> [--strict] | --x <n> --y <n>", pageData: true, area: "page", mutates: true,
              description: "Waits for a stable, unobstructed target and clicks once. A role always requires a unique match.",
              params: schema(["tab": tab, "ref": ref, "selector": selector, "strict": boolean("Require exactly one CSS match."), "generation": generation,
                              "role": string("Unique accessible role."), "name": string("Accessible name for role."),
                              "x": number("Viewport x in CSS pixels."), "y": number("Viewport y in CSS pixels."), "timeoutMs": timeoutMs, "session": session]),
              result: "{ id, url?, title?, loading?, clicked, closed?, x, y }"),
        .init(.tabsFill, "fill <@ref|selector> <value|--stdin> [--strict]", pageData: true, area: "page", mutates: true,
              description: "Replaces the value of a text field, select, checkbox, radio or editable region.",
              params: schema(["tab": tab, "ref": ref, "selector": selector, "strict": boolean("Require exactly one CSS match."), "generation": generation, "value": string("New value; for a checkbox, true or false."),
                              "timeoutMs": timeoutMs, "session": session],
                             required: ["value"]),
              result: "{ id, url, title, loading, filled }"),
        .init(.tabsType, "type [<@ref|selector>] <text|--stdin> [--strict]", pageData: true, area: "page", mutates: true,
              description: "Inserts text at the caret, optionally focusing an element first.",
              params: schema(["tab": tab, "ref": ref, "selector": selector, "strict": boolean("Require exactly one CSS match."), "generation": generation, "text": string("Text to insert."),
                              "timeoutMs": timeoutMs, "session": session],
                             required: ["text"]),
              result: "{ id, url, title, loading, typedLength }"),
        .init(.tabsPress, "press <key> [--target <@ref|selector>] [--strict]", pageData: true, area: "page", mutates: true,
              description: "Presses a key such as Enter, Tab, Escape, ArrowDown or a combination like Meta+a.",
              params: schema(["tab": tab, "ref": ref, "selector": selector, "strict": boolean("Require exactly one CSS match."), "generation": generation, "key": string("Key name or combination."),
                              "modifiers": ["type": "array", "items": ["type": "string", "enum": ["meta", "shift", "ctrl", "alt"]]],
                              "timeoutMs": timeoutMs, "session": session],
                             required: ["key"]),
              result: "{ id, url, title, loading, key, modifiers }"),
        .init(.tabsDialog, "dialog [status|accept|dismiss] [--stdin]", pageData: true, area: "page", mutates: true,
              description: "Inspects or answers the tab's JavaScript dialog. Supply prompt text on stdin with accept.",
              params: schema(["tab": tab, "action": ["type": "string", "enum": ["status", "accept", "dismiss"]],
                              "text": string("Prompt reply."), "session": session], required: ["tab", "action"]),
              result: "{ id, open, kind?, message?, accepted? }"),
        .init(.tabsEval, "eval <expression|--stdin> [--no-await]", pageData: true, area: "page", mutates: true,
              description: "Evaluates a JavaScript expression in the page. The value is untrusted page content and is not masked.",
              params: schema(["tab": tab, "expression": string("JavaScript expression."),
                              "awaitPromise": boolean("Wait for a returned promise (default true)."), "timeoutMs": timeoutMs, "session": session],
                             required: ["expression"]),
              result: "{ id, url, value }"),
        .init(.tabsViewport, "viewport WIDTHxHEIGHT --tab <id>", area: "tabs", mutates: true,
              description: "Resize a detached background tab. Use 200–4096 per side and at most 10 million points. Showing the tab restores window sizing.",
              params: schema(["tab": tab, "viewport": viewport, "session": session], required: ["tab", "viewport"]),
              result: "{ id, width, height }"),
        .init(.tabsScreenshot, "screenshot [--full-page] [--width <n>] [-o <path>] [--raw-base64] | --tiles --tab <id> -o <new-directory>", pageData: true, area: "page", mutates: false,
              description: "Capture a PNG or use --tiles for full-page PNGs and a manifest in a new directory. No masking.",
              params: schema(["tab": tab, "fullPage": boolean("Capture the whole document."),
                              "tileIndex": integer("Zero-based full-page tile, in row order.", minimum: 0, maximum: 255),
                              "tileSource": string("Source from tile zero. Required for subsequent tiles."),
                              "width": integer("Output width in pixels.", minimum: 1, maximum: 16_384), "timeoutMs": timeoutMs]),
              result: "{ id, url, title, mimeType, byteCount, width, height, dataBase64, tileIndex?, tileSource?, tileCount?, x?, y?, pageWidth?, pageHeight? }"),
        .init(.tabsClaim, "claim [--force]", area: "sessions", mutates: true,
              description: "Claims a tab for a session, so other sessions cannot change or close it.",
              params: schema(["tab": tab, "session": string("Session name (1-64 of A-Z a-z 0-9 . _ -)."),
                              "force": boolean("Take the tab over from another session.")], required: ["session"]),
              result: "{ id, session, previousSession }"),
        .init(.tabsRelease, "release", area: "sessions", mutates: true,
              description: "Releases a tab's claim. With a session, only that session's claim.",
              params: schema(["tab": tab, "session": string("Release only when this session holds the claim.")]),
              result: "{ id, released, previousSession }"),
        .init(.sessionsList, "sessions", area: "sessions", mutates: false,
              description: "Lists claimed tabs and isolated sessions, including those without an open tab.",
              result: "{ sessions: [{ name, tabIDs, tabCount, temporary?, persistent?, available?, spaceID?, profileID? }] }"),
        .init(.sessionsClose, "sessions close [<name>]", area: "sessions", mutates: true,
              description: "Closes claimed tabs and forgets the session. Only temporary sessions delete their Space and profile.",
              params: schema(["session": string("Session name.")], required: ["session"]),
              result: "{ session, closedTabIDs, closedCount }"),
        .init(.tabsFind, "find role <role> [--name <text>] [--strict] [--click]", pageData: true, area: "page", mutates: false,
              description: "Find visible elements by role and accessible name. The --click shortcut dispatches tabs.click and requires one match.",
              params: schema(["tab": tab, "role": string("Role."), "name": string("Accessible name."),
                              "strict": boolean("Require a single match."), "timeoutMs": timeoutMs], required: ["role"]),
              result: "{ id, generation, text, elements: [{ ref, role, name }], truncated }"),
        .init(.tabsGet, "get <text|name|role|value> <@ref|selector>", pageData: true, area: "page", mutates: false,
              description: "Read text, role, accessible name or a masked field value.",
              params: schema(["tab": tab, "ref": ref, "selector": selector, "generation": generation, "timeoutMs": timeoutMs,
                              "property": choice(["text", "name", "role", "value"])], required: ["property"]),
              result: "{ id, value }"),
        .init(.tabsIs, "is <visible|enabled|checked|editable> <@ref|selector>", pageData: true, area: "page", mutates: false,
              description: "Test a unique element for visibility, enabled state, selection or editability.",
              params: schema(["tab": tab, "ref": ref, "selector": selector, "generation": generation, "timeoutMs": timeoutMs,
                              "property": choice(["visible", "enabled", "checked", "editable"])], required: ["property"]),
              result: "{ id, value }"),
        .init(.tabsPdf, "pdf -o <path>", pageData: true, area: "page", mutates: false,
              description: "Print a web page to PDF. The output is unmasked.",
              params: schema(["tab": tab, "timeoutMs": timeoutMs]), result: "{ id, mimeType, byteCount, dataBase64 }"),
        .init(.tabsWatch, "watch --tab <id> [--network [--details --origin <origin>]] [--downloads] [--console]", pageData: true, area: "page", mutates: false,
              description: "Stream navigation and load events with optional network phases, console levels and download progress.",
              params: schema(["tab": tab, "network": boolean("Include network activity."),
                              "details": boolean("Report same-origin request paths, methods, transfer sizes, timing and failures."),
                              "origin": string("Required origin for detailed network events."), "console": boolean("Include console levels only."), "downloads": boolean("Include downloads."),
                              "timeoutMs": timeoutMs], required: ["tab"]), result: "{ id, event, sequence }"),
        .init(.tabsDownloads, "downloads", pageData: true, area: "page", mutates: false,
              description: "Download progress attributed to the selected tab. No paths or addresses.",
              params: schema(["tab": tab]), result: "{ id, downloads: [{ id, state, receivedBytes, totalBytes }] }"),
        .init(.tabsNetwork, "network", pageData: true, area: "page", mutates: false,
              description: "Most recent Resource Timing entries. No URLs, headers or bodies.",
              params: schema(["tab": tab, "timeoutMs": timeoutMs]), result: "{ id, resources: [{ type, start, duration, bytes }], truncated }"),
        .init(.accessLimit, "access limit --ttl <seconds> [--tab <id>] [--space <s>] [--origin <origin>] [--read-only]", area: "access", mutates: true,
              description: "Restrict every client, then deny access at expiry. Turn control off and on in Settings to reset.",
              params: schema(["tab": tab, "space": string("Space name or id."), "origin": string("Exact HTTP(S) origin. Implies read-only mode."),
                              "readOnly": boolean("Refuse mutations. Evaluation is always denied while limited."), "ttl": integer("Seconds.", minimum: 1, maximum: 86400)],
                             required: ["ttl"]), result: "{ limited, expired, readOnly, remainingSeconds, tab, space, origin }"),
        .init(.accessStatus, "access", area: "access", mutates: false,
              description: "Show the current browser-wide command limits.", result: "{ limited, expired, readOnly, remainingSeconds, tab, space, origin }"),
        .init(.spacesIsolate, "isolate <name> [--foreground]", area: "spaces", mutates: true,
              description: "Create a persistent Space and new profile in the background. Use --foreground to select it.",
              params: schema(["name": string("New Space and profile name."), "activate": boolean("Select the new Space.")],
                             required: ["name"]), result: "{ spaceID, profileID, active }"),
        .init(.spacesDestroyIsolation, "isolate destroy <space-id> --confirm <profile-id>", area: "spaces", mutates: true,
              description: "Permanently remove an empty CLI-created Space and its profile. Requires both full IDs.",
              params: schema(["spaceID": string("Full Space UUID."), "profileID": string("Confirm the full profile UUID.")],
                             required: ["spaceID", "profileID"]), result: "{ spaceID, profileID, destroyed }"),
        .init(.sessionsCreate, "sessions create <name> (--temporary | --persistent)", area: "sessions", mutates: true,
              description: "Open in a new background Space. Choose temporary for deletion on close or persistent to restore the session and its claims on restart.",
              params: schema(["session": session, "temporary": ["type": "boolean", "enum": [true]],
                              "persistent": ["type": "boolean", "enum": [true]]],
                             required: ["session"]), result: "{ session, spaceID, profileID, active, temporary, persistent }"),
        .init(.tabsUpload, "upload <@ref|selector> <file> [file ...] --tab <id> --origin <origin>", pageData: true, area: "page", mutates: true,
              description: "Attach 1–16 regular files totaling up to 512 KiB. A site may immediately send them.",
              params: schema(["tab": tab, "selector": selector, "ref": ref, "generation": generation, "session": session,
                              "origin": string("Intended HTTP(S) origin."), "filename": string("First base name."), "dataBase64": string("First file contents."),
                              "additional": ["type": "array", "minItems": 1, "maxItems": 15,
                                  "items": schema(["filename": string("Base name."), "dataBase64": string("File contents.")],
                                                  required: ["filename", "dataBase64"])]],
                             required: ["tab", "origin", "filename", "dataBase64"]), result: "{ id, byteCount, fileCount, attached }"),
    ]

    private static func choice(_ values: [String]) -> CLIControlJSONValue {
        ["type": "string", "enum": .array(values.map { .string($0) })]
    }
}

public extension CLIControlMethodDescriptor {
    var properties: [String: CLIControlJSONValue] { params["properties"]?.objectValue ?? [:] }

    /// Check the entire request before any tab, navigation or page state can change.
    func validate(_ values: [String: CLIControlJSONValue]) throws {
        func invalid(_ reason: String) -> CLIControlErrorBody { .init(.invalidParams, reason) }
        for item in params["required"]?.arrayValue ?? [] {
            if let key = item.stringValue, values[key] == nil { throw invalid("Missing \(key)") }
        }
        let fields = properties
        for (key, value) in values {
            guard let field = fields[key] else { throw invalid("Unknown parameter for \(name). Check methods \(name).") }
            guard Self.accepts(value, field) else { throw invalid("Invalid \(key) for \(name).") }
        }
        if let size = values["viewport"]?.stringValue,
           CLIControlViewport(size) == nil || values["activate"] == true {
            throw invalid("Use WIDTHxHEIGHT on a background tab, 200–4096 per side and at most 10 million points.")
        }
        if name == "tabs.screenshot", values["tileIndex"] != nil || values["tileSource"] != nil {
            guard let index = values["tileIndex"]?.intValue, values["tab"] != nil, values["fullPage"] == true,
                  values["width"] == nil, index == 0 ? values["tileSource"] == nil : values["tileSource"]?.stringValue?.isEmpty == false else {
                throw invalid("Tiles require a tab, fullPage, a tile index and the original source after tile zero. Omit width.")
            }
        }
        if name == "sessions.create", (values["temporary"] == true) == (values["persistent"] == true) {
            throw invalid("Choose exactly one session mode, temporary or persistent.")
        }
        if name == "tabs.watch", values["details"] == true || values["origin"] != nil {
            guard values["network"] == true, values["details"] == true, values["origin"]?.stringValue != nil else {
                throw invalid("Detailed events require --network --details --origin <origin>.")
            }
        }
        let roleTarget = name == "tabs.click" && values["role"] != nil
        if name == "tabs.click", values["name"] != nil && !roleTarget { throw invalid("A name requires a role.") }
        let targets = ["ref", "selector"].filter { values[$0] != nil }.count + (roleTarget ? 1 : 0)
        let point = values["x"] != nil || values["y"] != nil
        guard targets <= 1, !point || (targets == 0 && values["x"] != nil && values["y"] != nil),
              values["strict"] == nil || targets == 1 || name == "tabs.find",
              values["generation"] == nil || values["ref"] != nil,
              values["state"] == nil || values["selector"] != nil else {
            throw invalid("Conflicting or incomplete target.")
        }
        if ["tabs.get", "tabs.is", "tabs.click", "tabs.hover", "tabs.drag", "tabs.fill", "tabs.upload"].contains(name), targets == 0 && !point {
            throw invalid("A target is required.")
        }
        if name == "tabs.frame" {
            let snapshot = values["action"] == "snapshot"
            guard targets == (snapshot ? 0 : 1), snapshot || values["interactive"] == nil,
                  (values["action"] == "fill") == (values["value"] != nil), values["name"] != "" else {
                throw invalid("Use snapshot, click with a target, or fill with a target and value.")
            }
        }
        if name == "tabs.drag", values["destination"] == "" { throw invalid("Empty destination.") }
        for key in ["tab", "window", "space", "selector", "ref", "role", "generation", "search"] where values[key] == "" {
            throw invalid("Empty \(key).")
        }
    }

    private static func accepts(_ value: CLIControlJSONValue, _ field: CLIControlJSONValue) -> Bool {
        if let options = field["enum"]?.arrayValue, !options.contains(value) { return false }
        switch field["type"]?.stringValue {
        case "string": return value.stringValue != nil
        case "boolean": return value.boolValue != nil
        case "integer":
            guard let n = value.intValue else { return false }
            return n >= (field["minimum"]?.intValue ?? .min) && n <= (field["maximum"]?.intValue ?? .max)
        case "number": return value.doubleValue.map { $0.isFinite && $0 >= 0 } ?? false
        case "object":
            guard let fields = field["properties"]?.objectValue, let object = value.objectValue,
                  field["required"]?.arrayValue?.allSatisfy({ object[$0.stringValue ?? ""] != nil }) == true else { return false }
            return object.allSatisfy { key, item in fields[key].map { accepts(item, $0) } ?? false }
        case "array":
            guard let items = value.arrayValue, let item = field["items"],
                  Int64(items.count) >= (field["minItems"]?.intValue ?? 0),
                  Int64(items.count) <= (field["maxItems"]?.intValue ?? .max) else { return false }
            return items.allSatisfy { accepts($0, item) }
        default: return false
        }
    }
}

extension CLIControlMethod {
    /// JSON Schema for wire results. Optional properties cover redaction, event and delta variants.
    var resultSchema: CLIControlJSONValue {
        typealias J = CLIControlJSONValue
        let text: J = ["type": "string"], integer: J = ["type": "integer"], flag: J = ["type": "boolean"]
        let number: J = ["type": "number"], nullable: J = ["type": ["string", "null"]]
        func array(_ item: J) -> J { ["type": "array", "items": item] }
        func object(_ keys: String, _ extra: [String: J] = [:]) -> J {
            var fields = extra
            for key in keys.split(separator: " ") { fields[String(key)] = text }
            return ["type": "object", "properties": .object(fields)]
        }
        let download = array(object("id state", ["receivedBytes": integer, "totalBytes": ["type": ["integer", "null"]]]))
        let resource = object("type", ["start": number, "duration": number, "bytes": integer])
        let timing = object("id", ["resources": array(resource), "truncated": flag])
        func page(_ more: [String: J] = [:]) -> J {
            object("id url title", more.merging(["loading": flag, "restricted": flag]) { old, _ in old })
        }
        switch self {
        case .hello, .status:
            return object("app version bundleID socket", ["protocol": integer, "minClientProtocol": integer, "pid": integer,
                "windowCount": integer, "spaceCount": integer, "tabCount": integer, "activeWindowID": nullable,
                "activeSpaceID": nullable, "activeSpaceName": nullable, "activeTabID": nullable])
        case .methods:
            return object("", ["methods": array(object("name usage area description result", [
                "mutates": flag, "pageData": flag, "raisesIndicator": flag, "params": ["type": "object"], "resultSchema": ["type": "object"]]))])
        case .spacesList: return object("", ["spaces": array(object("id name profileID profileName", ["isolated": flag, "active": flag, "tabCount": integer]))])
        case .spacesActivate: return object("windowID spaceID spaceName")
        case .spacesIsolate, .sessionsCreate: return object("spaceID profileID session", ["active": flag, "temporary": flag, "persistent": flag])
        case .spacesDestroyIsolation: return object("spaceID profileID", ["destroyed": flag])
        case .tabsUpload: return object("id", ["attached": flag, "byteCount": integer, "fileCount": integer])
        case .windowsList: return object("", ["windows": array(object("id title activeSpaceID activeSpaceName", ["active": flag, "tabCount": integer, "restricted": flag]))])
        case .tabsList, .tabsOpen:
            let row = object("id occurrenceID windowID spaceID spaceName profileID title url", [
                "active": flag, "loading": flag, "pinned": flag, "live": flag, "restricted": flag, "session": nullable])
            return self == .tabsList ? object("", ["tabs": array(row)]) : row
        case .tabsActivate: return object("id windowID spaceID", ["active": flag])
        case .tabsClose: return object("id", ["closed": flag])
        case .tabsNavigate, .tabsReload, .tabsBack, .tabsForward: return page()
        case .tabsWait: return page(["satisfied": flag])
        case .tabsRead: return object("id title url text", ["truncated": flag])
        case .tabsSnapshot, .tabsFind:
            let element = object("ref frame role tag name type accept value placeholder href src", ["multiple": flag, "disabled": flag, "checked": flag, "crossOrigin": flag])
            return object("id url title text kind source", ["generation": nullable, "truncated": flag, "elements": array(element),
                "revision": integer, "baseRevision": integer, "start": integer, "removed": integer, "inserted": integer])
        case .tabsHover: return page(["hovered": flag, "x": number, "y": number])
        case .tabsDrag: return page(["dragged": flag, "mode": text])
        case .tabsFrame: return object("id generation text title url", ["elements": array(["type": "object"]),
            "truncated": flag, "clicked": flag, "filled": flag])
        case .tabsClick: return page(["clicked": flag, "closed": flag, "x": number, "y": number])
        case .tabsFill: return page(["filled": flag])
        case .tabsType: return page(["typedLength": integer])
        case .tabsPress: return page(["key": text, "modifiers": array(text)])
        case .tabsDialog: return object("id kind message", ["open": flag, "accepted": flag])
        case .tabsEval: return object("id url", ["value": [:]])
        case .tabsGet: return object("id", ["value": nullable])
        case .tabsIs: return object("id", ["value": flag])
        case .tabsViewport: return object("id", ["width": integer, "height": integer])
        case .tabsScreenshot: return object("id url title mimeType dataBase64 tileSource", ["byteCount": integer, "width": integer,
            "height": integer, "reduced": flag, "tileIndex": integer, "tileCount": integer, "x": integer, "y": integer,
            "pageWidth": integer, "pageHeight": integer])
        case .tabsPdf: return object("id url title mimeType dataBase64", ["byteCount": integer])
        case .tabsClaim: return object("id session", ["previousSession": nullable])
        case .tabsRelease: return object("id", ["released": flag, "previousSession": nullable])
        case .sessionsList: return object("", ["sessions": array(object("name spaceID profileID", ["temporary": flag, "persistent": flag, "available": flag, "tabCount": integer, "tabIDs": array(text)]))])
        case .sessionsClose: return object("session", ["destroyed": flag, "closedCount": integer, "closedTabIDs": array(text)])
        case .tabsDownloads: return object("id", ["downloads": download])
        case .tabsNetwork: return timing
        case .tabsWatch: return page(["live": flag, "event": text, "sequence": integer, "downloads": download,
            "network": object("phase type request method path error", ["status": integer, "resources": array(resource),
                "cached": flag, "serviceWorker": flag, "bytes": integer, "elapsedMs": integer, "truncated": flag]),
            "navigation": text, "console": object("level"), "dropped": integer, "source": text])
        case .accessLimit, .accessStatus:
            return object("", ["limited": flag, "expired": flag, "readOnly": flag, "remainingSeconds": integer, "tab": nullable,
                               "space": nullable, "origin": nullable])
        }
    }
}
