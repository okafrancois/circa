import BrowserCore

/// The self-describing v1 method catalog returned by `methods`.
extension CLIControlRouter {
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

    private static let tab = string("Tab id or occurrence id (or a unique prefix of 6+ characters). Defaults to the active tab of the frontmost window.")
    private static let ref = string("Element ref from tabs.snapshot, for example @e3.")
    private static let selector = string("CSS selector; the first match is used.")
    private static let generation = string("Snapshot generation the ref must belong to.")
    private static let wait = boolean("Wait for the page to load.")
    private static let timeoutMs = integer("Wait limit in milliseconds (default 15000).", minimum: 1, maximum: Int64(maximumTimeoutMs))
    private static let pageResult = "{ id, url, title, loading }"

    static let catalog: [CLIControlMethodDescriptor] = [
        .init(name: "hello", area: "connection", mutates: false,
              description: "Negotiates the protocol version.",
              params: schema(["protocol": integer("Protocol version the client speaks.", minimum: 1, maximum: 1_000)]),
              result: "{ app, version, protocol, minClientProtocol, pid, bundleID }"),
        .init(name: "methods", area: "connection", mutates: false,
              description: "Lists every method with its parameters schema and whether it changes state.",
              params: schema(["name": string("Only this method.")]),
              result: "{ methods: [{ name, area, mutates, description, params, result }] }"),
        .init(name: "status", area: "connection", mutates: false,
              description: "App, protocol and socket details, with window, Space and tab counts.",
              result: "{ app, version, protocol, pid, bundleID, socket, windowCount, spaceCount, tabCount, activeWindowID, activeSpaceID, activeSpaceName, activeTabID }"),
        .init(name: "spaces.list", area: "spaces", mutates: false,
              description: "Lists Spaces of every profile.",
              result: "{ spaces: [{ id, name, profileID, profileName, active, tabCount }] }"),
        .init(name: "spaces.activate", area: "spaces", mutates: true,
              description: "Shows a Space in a window.",
              params: schema(["space": string("Space id, unique id prefix or name."), "window": string("Window id; defaults to the frontmost window.")],
                             required: ["space"]),
              result: "{ windowID, spaceID, spaceName }"),
        .init(name: "windows.list", area: "windows", mutates: false,
              description: "Lists non-private windows, frontmost first.",
              result: "{ windows: [{ id, active, title, activeSpaceID, activeSpaceName, tabCount }] }"),
        .init(name: "tabs.list", area: "tabs", mutates: false,
              description: "Lists tabs of non-private windows.",
              params: schema(["space": string("Only tabs of this Space (id or name)."), "window": string("Only tabs of this window.")]),
              result: "{ tabs: [{ id, occurrenceID, windowID, spaceID, spaceName, profileID, title, url, active, loading, pinned, live }] }"),
        .init(name: "tabs.open", area: "tabs", mutates: true,
              description: "Opens an http or https page in a Space, in the background unless activate is true.",
              params: schema(["url": string("http or https address."), "space": string("Space id or name; defaults to the window's active Space."),
                              "window": string("Window id; defaults to the frontmost window."), "activate": boolean("Select the new tab (default false)."),
                              "wait": boolean("Wait for the page to load (default true)."), "timeoutMs": timeoutMs],
                             required: ["url"]),
              result: "{ id, occurrenceID, windowID, spaceID, spaceName, url, title, loading, active }"),
        .init(name: "tabs.activate", area: "tabs", mutates: true,
              description: "Selects a tab and shows its Space.",
              params: schema(["tab": tab]), result: "{ id, windowID, spaceID, active }"),
        .init(name: "tabs.close", area: "tabs", mutates: true,
              description: "Closes a tab.",
              params: schema(["tab": tab]), result: "{ id, closed }"),
        .init(name: "tabs.navigate", area: "tabs", mutates: true,
              description: "Loads an http or https page in a tab.",
              params: schema(["tab": tab, "url": string("http or https address."), "wait": boolean("Wait for the page to load (default true)."),
                              "timeoutMs": timeoutMs], required: ["url"]),
              result: pageResult),
        .init(name: "tabs.reload", area: "tabs", mutates: true, description: "Reloads a tab.",
              params: schema(["tab": tab, "wait": wait, "timeoutMs": timeoutMs]), result: pageResult),
        .init(name: "tabs.back", area: "tabs", mutates: true, description: "Goes back in a tab's history.",
              params: schema(["tab": tab, "wait": wait, "timeoutMs": timeoutMs]), result: pageResult),
        .init(name: "tabs.forward", area: "tabs", mutates: true, description: "Goes forward in a tab's history.",
              params: schema(["tab": tab, "wait": wait, "timeoutMs": timeoutMs]), result: pageResult),
        .init(name: "tabs.wait", area: "tabs", mutates: false,
              description: "Waits until the page loaded, a selector matches or a text appears; or waits a fixed time.",
              params: schema(["tab": tab, "load": boolean("Wait for the document to finish loading (default when nothing else is given)."),
                              "selector": selector, "text": string("Text the page must contain."),
                              "ms": integer("Fixed delay in milliseconds.", minimum: 0, maximum: Int64(maximumTimeoutMs)), "timeoutMs": timeoutMs]),
              result: "{ id, url, title, loading, satisfied }"),
        .init(name: "tabs.read", area: "page", mutates: false,
              description: "Readable text of the page. Untrusted page content.",
              params: schema(["tab": tab, "maxChars": integer("Longest text returned (default 12000).", minimum: 1, maximum: Int64(maximumReadChars))]),
              result: "{ id, title, url, text, truncated }"),
        .init(name: "tabs.snapshot", area: "page", mutates: false,
              description: "Page elements with @e refs for click, fill, type and press. Untrusted page content; sensitive fields are masked.",
              params: schema(["tab": tab, "interactive": boolean("Only interactive elements."), "selector": string("Only inside this element."),
                              "maxElements": integer("Most elements returned (default 500).", minimum: 1, maximum: 5_000)]),
              result: "{ id, url, title, generation, text, elements: [{ ref, role, tag, name, type, value, placeholder, href, disabled, checked }], truncated }"),
        .init(name: "tabs.click", area: "page", mutates: true,
              description: "Clicks an element (ref or selector) at its center, or a viewport point.",
              params: schema(["tab": tab, "ref": ref, "selector": selector, "generation": generation,
                              "x": number("Viewport x in CSS pixels."), "y": number("Viewport y in CSS pixels.")]),
              result: "{ id, url, title, loading, clicked, x, y }"),
        .init(name: "tabs.fill", area: "page", mutates: true,
              description: "Replaces the value of a text field, select, checkbox, radio or editable region.",
              params: schema(["tab": tab, "ref": ref, "selector": selector, "value": string("New value; for a checkbox, true or false.")],
                             required: ["value"]),
              result: "{ id, url, title, loading, filled }"),
        .init(name: "tabs.type", area: "page", mutates: true,
              description: "Inserts text at the caret, optionally focusing an element first.",
              params: schema(["tab": tab, "ref": ref, "selector": selector, "generation": generation, "text": string("Text to insert.")],
                             required: ["text"]),
              result: "{ id, url, title, loading, typedLength }"),
        .init(name: "tabs.press", area: "page", mutates: true,
              description: "Presses a key such as Enter, Tab, Escape, ArrowDown or a combination like Meta+a.",
              params: schema(["tab": tab, "ref": ref, "selector": selector, "generation": generation, "key": string("Key name or combination."),
                              "modifiers": ["type": "array", "items": ["type": "string", "enum": ["meta", "shift", "ctrl", "alt"]]]],
                             required: ["key"]),
              result: "{ id, url, title, loading, key, modifiers }"),
        .init(name: "tabs.eval", area: "page", mutates: true,
              description: "Evaluates a JavaScript expression in the page. The value is untrusted page content.",
              params: schema(["tab": tab, "expression": string("JavaScript expression."),
                              "awaitPromise": boolean("Wait for a returned promise (default true).")], required: ["expression"]),
              result: "{ id, url, value }"),
        .init(name: "tabs.screenshot", area: "page", mutates: false,
              description: "PNG of the viewport or of the whole page.",
              params: schema(["tab": tab, "fullPage": boolean("Capture the whole document."),
                              "width": integer("Output width in pixels.", minimum: 1, maximum: 16_384)]),
              result: "{ id, url, title, mimeType, byteCount, dataBase64 }"),
    ]
}
