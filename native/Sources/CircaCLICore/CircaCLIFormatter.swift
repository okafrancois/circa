import CLIControlCore
import Foundation

/// Turns RPC results into terminal output. Page-derived text is always framed (text mode) or
/// sanitized (JSON mode) so an agent reading the output can tell data from instructions.
public struct CircaCLIFormatter {
    public var json: Bool
    /// Supplies the frame nonce; tests may pin it.
    public var makeNonce: () -> String

    public init(json: Bool, makeNonce: @escaping () -> String = CLIControlUntrustedContent.makeNonce) {
        self.json = json
        self.makeNonce = makeNonce
    }

    /// The text printed on standard error for a failed request. What the page threw is page text: it
    /// is framed, and everything else is kept on one line.
    public func render(_ error: CLIControlErrorBody) -> String {
        if json {
            let value: CLIControlJSONValue = [
                "error": ["code": .string(error.code), "message": .string(error.message)],
                "untrustedPageContent": .bool(error.knownCode == .pageException),
            ]
            return Self.compactJSON(CLIControlUntrustedContent.sanitizeJSON(value)) + "\n"
        }
        if error.knownCode == .pageException {
            return "circa: [\(error.code)] The page threw an exception.\n" + frame(error.message) + "\n"
        }
        return "circa: " + Self.oneLine("[\(error.code)] \(error.message)") + "\n"
    }

    /// The text printed on standard output for a result, newline-terminated.
    public func render(_ invocation: CircaCLIInvocation, result: CLIControlJSONValue) -> String {
        if json {
            // A frame would break the JSON: page-derived results carry a flag instead.
            var sanitized = CLIControlUntrustedContent.sanitizeJSON(result)
            if CircaCLIParser.pageContentMethods.contains(invocation.method), var fields = sanitized.objectValue {
                fields["untrustedPageContent"] = true
                sanitized = .object(fields)
            }
            return (invocation.output == .stream ? Self.compactJSON(sanitized) : Self.prettyJSON(sanitized)) + "\n"
        }
        let text: String
        switch invocation.output {
        case .status: text = Self.keyValues(result, preferred: ["app", "version", "protocol", "socket", "pid", "bundleID"])
        case .methods:
            // A filtered catalog is still an array on the wire. Show the requested schema.
            let descriptor = invocation.params["name"] == nil ? nil : result["methods"]?[0]
            text = Self.methods(descriptor ?? result)
        case .inventory(let kind): text = Self.inventory(kind, result)
        case .opened:
            if let id = result["id"] ?? result["tab"]?["id"], let shown = Self.scalar(id) { text = shown }
            else { text = Self.action(result) }
        case .action, .upload, .trace, .mcp: text = Self.action(result)
        case .pageText: text = pageText(result)
        case .snapshot: text = snapshot(result)
        case .eval: text = eval(result)
        case .predicate: text = result["value"] == true ? "true" : "false"
        case .screenshot, .screenshotTiles, .pdf: text = result["path"]?.stringValue ?? Self.action(result)
        case .call, .stream:
            let pretty = Self.prettyJSON(CLIControlUntrustedContent.sanitizeJSON(result))
            text = CircaCLIParser.pageContentMethods.contains(invocation.method) ? frame(pretty) : pretty
        }
        return text.hasSuffix("\n") ? text : text + "\n"
    }

    // MARK: Page-derived content

    func frame(_ text: String) -> String { CLIControlUntrustedContent.wrap(text, nonce: makeNonce()) }

    func pageText(_ result: CLIControlJSONValue) -> String {
        if let text = result.stringValue { return frame(text) }
        let body = result["text"]?.stringValue ?? result["content"]?.stringValue ?? ""
        var lines: [String] = []
        if let title = result["title"]?.stringValue { lines.append("Title: " + title) }
        if let url = result["url"]?.stringValue { lines.append("URL: " + url) }
        if !lines.isEmpty { lines.append("") }
        lines.append(body)
        var output = Self.tabHeader(result) + frame(lines.joined(separator: "\n"))
        if result["truncated"]?.boolValue == true { output += "\n(truncated: raise --max-chars to read more)" }
        return output
    }

    func snapshot(_ result: CLIControlJSONValue) -> String {
        if let text = result.stringValue { return frame(text) }
        var lines: [String] = []
        if let title = result["title"]?.stringValue { lines.append("Title: " + title) }
        if let url = result["url"]?.stringValue { lines.append("URL: " + url) }
        if !lines.isEmpty { lines.append("") }
        if let kind = result["kind"]?.stringValue, kind != "full" {
            lines.append(kind == "unchanged" ? "(unchanged)" : "Replace \(result["removed"]?.intValue ?? 0) lines at index \(result["start"]?.intValue ?? 0)")
            lines.append(result["text"]?.stringValue ?? "")
        } else if let outline = (result["text"] ?? result["tree"])?.stringValue, !outline.isEmpty {
            // Circa's own outline of the elements, already one element per line.
            lines.append(outline)
        } else if let elements = (result["elements"] ?? result["nodes"])?.arrayValue {
            lines += elements.map(Self.element)
            if elements.isEmpty { lines.append("(no matching elements)") }
        } else {
            lines.append(Self.prettyJSON(result))
        }
        var output = Self.tabHeader(result) + frame(lines.joined(separator: "\n"))
        if result["truncated"]?.boolValue == true { output += "\n(truncated: raise --max-elements to see more)" }
        return output
    }

    func eval(_ result: CLIControlJSONValue) -> String {
        let value: String
        if let json = result["valueJSON"]?.stringValue {
            value = json
        } else if let object = result.objectValue, object.keys.contains("value") {
            let inner = object["value"] ?? .null
            value = inner.stringValue ?? Self.prettyJSON(inner)
        } else {
            value = result.stringValue ?? Self.prettyJSON(result)
        }
        return Self.tabHeader(result) + frame(value)
    }

    static func tabHeader(_ result: CLIControlJSONValue) -> String {
        guard let id = (result["id"] ?? result["tab"]).flatMap(scalar) else { return "" }
        return "Tab \(id)\n"
    }

    static func element(_ element: CLIControlJSONValue) -> String {
        guard let object = element.objectValue else { return oneLine(scalar(element) ?? prettyJSON(element)) }
        var parts: [String] = []
        if var ref = object["ref"]?.stringValue {
            if !ref.hasPrefix("@") { ref = "@" + ref }
            parts.append(ref)
        }
        if let role = object["role"]?.stringValue { parts.append(role) }
        if let name = object["name"]?.stringValue { parts.append("\"" + oneLine(name) + "\"") }
        for key in object.keys.sorted() where !["ref", "role", "name"].contains(key) {
            guard let value = object[key], let shown = scalar(value) else { continue }
            if value == .bool(false) || shown.isEmpty { continue }
            parts.append(value == .bool(true) ? key : "\(key)=\(oneLine(shown))")
        }
        return parts.joined(separator: " ")
    }

    // MARK: Plain results

    static func action(_ result: CLIControlJSONValue) -> String {
        switch result {
        case .null, .bool(true): return "OK"
        case .object(let fields) where fields.isEmpty: return "OK"
        case .object: return keyValues(result, preferred: ["id", "tab", "space", "window", "title", "url"])
        default: return oneLine(scalar(result) ?? prettyJSON(result))
        }
    }

    static func keyValues(_ result: CLIControlJSONValue, preferred: [String]) -> String {
        guard let object = result.objectValue else { return scalar(result).map(oneLine) ?? prettyJSON(result) }
        let keys = preferred.filter { object[$0] != nil } + object.keys.filter { !preferred.contains($0) }.sorted()
        let width = keys.map(\.count).max() ?? 0
        return keys.map { key in
            let value = object[key] ?? .null
            let shown = oneLine(scalar(value) ?? compactJSON(value))
            return key.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + shown
        }.joined(separator: "\n")
    }

    static func methods(_ result: CLIControlJSONValue) -> String {
        let list = result.arrayValue ?? result["methods"]?.arrayValue
        guard let list else {
            // One method's descriptor.
            guard let object = result.objectValue else { return prettyJSON(result) }
            var lines: [String] = []
            if let name = object["name"]?.stringValue { lines.append(name + (object["mutates"]?.boolValue == true ? "  (mutates)" : "")) }
            if let description = object["description"]?.stringValue ?? object["summary"]?.stringValue { lines.append(description) }
            if let params = object["params"] { lines += ["", "Params:", prettyJSON(params)] }
            if let shape = object["result"] { lines += ["", "Result:", shape.stringValue ?? prettyJSON(shape)] }
            return lines.isEmpty ? prettyJSON(result) : lines.joined(separator: "\n")
        }
        let rows = list.map { method -> [String] in
            [method["name"]?.stringValue ?? "?",
             method["mutates"]?.boolValue == true ? "yes" : "",
             oneLine(method["description"]?.stringValue ?? method["summary"]?.stringValue ?? "")]
        }
        return table(header: ["METHOD", "MUTATES", "DESCRIPTION"], rows: rows, empty: "No methods.")
    }

    static let inventoryColumns: [CircaCLIInventory: [String]] = [
        .spaces: ["id", "name", "profileName", "active", "tabCount", "isolated"],
        .windows: ["id", "active", "activeSpaceName", "restricted", "title", "tabCount"],
        .tabs: ["id", "spaceName", "session", "active", "pinned", "loading", "restricted", "title", "url"],
        .sessions: ["name", "tabCount", "tabIDs", "temporary", "persistent", "available", "spaceID", "profileID"],
    ]

    static func inventory(_ kind: CircaCLIInventory, _ result: CLIControlJSONValue) -> String {
        let items = result.arrayValue ?? result[kind.rawValue]?.arrayValue ?? result["items"]?.arrayValue
        guard let items else { return action(result) }
        let present = Set(items.compactMap(\.objectValue).flatMap(\.keys))
        var columns = (inventoryColumns[kind] ?? []).filter(present.contains)
        if columns.isEmpty { columns = present.sorted() }
        let limits = ["title": 60, "url": 80, "name": 40]
        let rows = items.map { item in
            columns.map { column -> String in
                guard let value = item[column] else { return "" }
                if value == .bool(true) { return "yes" }
                if value == .bool(false) || value == .null { return "" }
                let text = value["name"]?.stringValue ?? scalar(value) ?? compactJSON(value)
                return truncate(oneLine(text), to: limits[column] ?? 48)
            }
        }
        return table(header: columns.map { $0.uppercased() }, rows: rows, empty: "No \(kind.rawValue).")
    }

    static func table(header: [String], rows: [[String]], empty: String) -> String {
        guard !rows.isEmpty else { return empty }
        let all = [header] + rows
        var widths = Array(repeating: 0, count: header.count)
        for row in all { for (index, cell) in row.enumerated() { widths[index] = max(widths[index], cell.count) } }
        return all.map { row in
            row.enumerated().map { index, cell in
                index == row.count - 1 ? cell : cell.padding(toLength: widths[index], withPad: " ", startingAt: 0)
            }.joined(separator: "  ").replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        }.joined(separator: "\n")
    }

    // MARK: Values

    static func scalar(_ value: CLIControlJSONValue) -> String? {
        switch value {
        case .string(let text): return text
        case .int(let number): return String(number)
        case .double(let number): return String(number)
        case .bool(let flag): return flag ? "true" : "false"
        case .null: return ""
        default: return nil
        }
    }

    /// Single-line, sanitized display text: page titles and URLs are page-controlled.
    static func oneLine(_ text: String) -> String {
        CLIControlUntrustedContent.sanitizeSingleLine(text)
    }

    static func truncate(_ text: String, to limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }

    public static func prettyJSON(_ value: CLIControlJSONValue) -> String {
        encode(value, [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    static func compactJSON(_ value: CLIControlJSONValue) -> String {
        encode(value, [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func encode(_ value: CLIControlJSONValue, _ formatting: JSONEncoder.OutputFormatting) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = formatting
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else { return "null" }
        return text
    }
}

/// Saves the PNG of a `tabs.screenshot` result and builds the summary printed instead of base64.
public enum CircaCLIScreenshot {
    static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    public static func defaultPath(temporaryDirectory: URL) -> String {
        let stamp = Int(Date().timeIntervalSince1970)
        let suffix = String(UInt32.random(in: .min ... .max), radix: 16)
        return temporaryDirectory.appendingPathComponent("circa-screenshot-\(stamp)-\(suffix).png").path
    }

    /// Writes the decoded PNG to `path` and returns the summary: id, url, title, path, byteCount
    /// (plus the base64 data when `rawBase64` is set).
    public static func save(_ result: CLIControlJSONValue, to path: String, rawBase64: Bool) throws -> CLIControlJSONValue {
        guard let encoded = (result["dataBase64"] ?? result["data"])?.stringValue,
              let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else {
            throw CircaCLIClientError.protocolViolation("the screenshot result has no base64 PNG data")
        }
        guard data.starts(with: pngSignature) else {
            throw CircaCLIClientError.protocolViolation("the screenshot data is not a PNG image")
        }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw CircaCLIClientError.localFailure("Cannot write the screenshot to \(url.path): \(error.localizedDescription)")
        }
        var summary: [String: CLIControlJSONValue] = ["path": .string(url.path), "byteCount": .int(Int64(data.count))]
        for key in ["id", "url", "title", "width", "height", "reduced"] { if let value = result[key] { summary[key] = value } }
        if rawBase64 { summary["dataBase64"] = .string(encoded) }
        return .object(summary)
    }
}
