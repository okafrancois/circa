import BrowserCore
import BrowserEngine
import BrowserShell
import Foundation

/// A single splice on outline lines. Revisions let consumers detect another reader in their session.
struct CLIControlDiffCache {
    struct Key: Hashable {
        let tab: UUID
        let session: String?
        let selector: String?
        let interactive: Bool
        let maximum: Int
    }
    private struct Entry {
        let key: Key
        let generation: String
        let url: String
        let revision: Int64
        let text: String
    }
    private var entries: [Entry] = []
    private var revision: Int64 = 0

    mutating func compare(_ snapshot: CLIControlJSONValue, key: Key) -> CLIControlJSONValue {
        guard var fields = snapshot.objectValue, let generation = fields["generation"]?.stringValue,
              let url = fields["url"]?.stringValue, let text = fields["text"]?.stringValue else { return snapshot }
        let previous = entries.first { $0.key == key }
        entries.removeAll { $0.key == key }
        revision += 1
        fields["revision"] = .int(revision)
        fields["kind"] = "full"
        guard text.utf8.count + url.utf8.count + generation.utf8.count + (key.selector?.utf8.count ?? 0) <= 262144 else {
            return .object(fields)
        }
        if entries.count >= 16 { entries.removeFirst() }
        entries.append(Entry(key: key, generation: generation, url: url, revision: revision, text: text))
        guard let previous, previous.url == url, previous.generation == generation else { return .object(fields) }
        let old = previous.text.split(separator: "\n", omittingEmptySubsequences: false)
        let new = text.split(separator: "\n", omittingEmptySubsequences: false)
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        var end = 0
        while end < min(old.count, new.count) - prefix, old[old.count - end - 1] == new[new.count - end - 1] { end += 1 }
        fields.removeValue(forKey: "elements")
        fields["kind"] = previous.text == text ? "unchanged" : "delta"
        fields["baseRevision"] = .int(previous.revision)
        fields["start"] = .int(Int64(prefix))
        fields["removed"] = .int(Int64(old.count - prefix - end))
        fields["inserted"] = .int(Int64(new.count - prefix - end))
        fields["text"] = .string(new[prefix..<(new.count - end)].joined(separator: "\n"))
        return .object(fields)
    }
}

extension CLIControlRouter {
    func inspectTab(_ params: CLIControlParams, predicate: Bool) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params)
        let ref = try params.string("ref")
        let script = CLIControlPageScripts.inspectScript(ref: ref, selector: try params.string("selector"),
            generation: try params.string("generation"), property: try params.required("property"))
        let result = try await runScript(surface, script, ref: ref)
        guard let value = result["value"], !predicate || value.boolValue != nil else {
            throw CLIControlErrorBody(.internalError, "Invalid element result.")
        }
        return ["id": .string(tab.tabID.rawValue.uuidString), "value": value]
    }

    func pdfTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params)
        let data = try await surface.cliCapturePDF()
        guard data.count < (CLIControlMaxResponseBytes - 1024) * 3 / 4 else {
            throw CLIControlErrorBody(.internalError, "PDF exceeds the response limit.")
        }
        return ["id": .string(tab.tabID.rawValue.uuidString), "mimeType": "application/pdf",
                "byteCount": .int(Int64(data.count)), "dataBase64": .string(data.base64EncodedString())]
    }

    func downloads(_ tab: CLIControlTabEntry) -> CLIControlJSONValue {
        let items = tab.profileID.flatMap { app?.environment?.downloads.snapshots(profileID: $0) } ?? []
        let rows: [CLIControlJSONValue] = items.filter { $0.owner.sourceOccurrenceID == tab.occurrenceID }.map {
            ["id": .string($0.key.id.uuidString), "state": .string($0.state.rawValue),
             "receivedBytes": .int($0.receivedBytes), "totalBytes": $0.totalBytes.map { .int($0) } ?? .null]
        }
        return ["id": .string(tab.tabID.rawValue.uuidString), "downloads": .array(rows)]
    }

    func networkTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let (tab, surface) = try await resolveTabSurface(params)
        return try await timing(tab, surface)
    }

    private func timing(_ tab: CLIControlTabEntry, _ surface: ControlSurface) async throws -> CLIControlJSONValue {
        let sample = try await runScript(surface, """
        (() => {
          const entries = performance.getEntriesByType("resource");
          return { truncated: entries.length > 64, resources: entries.slice(-64).map(e => ({
            type: e.initiatorType, start: e.startTime, duration: e.duration, bytes: e.transferSize
          })) };
        })()
        """)
        // The script runs in the page world. Project only known fields and resource types.
        let types: Set<String> = ["script", "link", "img", "fetch", "xmlhttprequest", "iframe", "css", "audio", "video", "beacon", "font"]
        let rows: [CLIControlJSONValue] = (sample["resources"]?.arrayValue ?? []).suffix(64).compactMap { row in
            guard let start = row["start"]?.doubleValue, let duration = row["duration"]?.doubleValue,
                  let bytes = row["bytes"]?.intValue else { return nil }
            let type = row["type"]?.stringValue ?? ""
            return ["type": .string(types.contains(type) ? type : "other"), "start": .number(start),
                    "duration": .number(duration), "bytes": .int(bytes)]
        }
        return ["id": .string(tab.tabID.rawValue.uuidString), "resources": .array(rows),
                "truncated": .bool(sample["truncated"] == true)]
    }

    func watchTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(try timeout(params)))
        let withNetwork = try params.bool("network") == true
        let withDownloads = try params.bool("downloads") == true
        if limit?.origin != nil && withDownloads { throw CLIControlLimit.denied }
        let (initial, _) = try await resolveTab(params)
        let id = CLIControlJSONValue.string(initial.tabID.rawValue.uuidString)
        var sequence: Int64 = 0
        var previous: CLIControlJSONValue?
        repeat {
            let inventory = try await makeInventory()
            guard let tab = inventory.tabs.first(where: { $0.occurrenceID == initial.occurrenceID && $0.window.id == initial.window.id }) else {
                return ["id": id, "event": "closed", "sequence": .int(sequence + 1)]
            }
            guard limit?.admits(tab) ?? true else { throw CLIControlLimit.denied }
            var fields: [String: CLIControlJSONValue] = ["id": id, "live": false]
            if let surface = tab.window.session.surface(for: tab.occurrenceID) {
                fields = Self.pageSummary(tab, surface).objectValue ?? fields
                fields["live"] = true
                if withNetwork, surface.cliAccess == .allowed, !surface.navigationState.isLoading {
                    fields["network"] = try await timing(tab, surface)
                }
            }
            if withDownloads { fields["downloads"] = downloads(tab)["downloads"] }
            try Task.checkCancellation()
            guard limit?.admits(tab) ?? true else { throw CLIControlLimit.denied }
            if previous != .object(fields) {
                sequence += 1
                previous = .object(fields)
                fields["sequence"] = .int(sequence)
                fields["event"] = sequence == 1 ? "initial" : "changed"
                guard let send = CLIControlStream.emit, await send(.object(fields)) else { throw CancellationError() }
            }
            try await Task.sleep(until: min(deadline, .now.advanced(by: .milliseconds(250))), clock: .continuous)
        } while .now < deadline
        return ["id": id, "event": "done", "sequence": .int(sequence + 1)]
    }
}
