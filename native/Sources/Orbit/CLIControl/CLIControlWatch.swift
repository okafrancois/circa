import BrowserCore
import BrowserEngine
import BrowserShell
import Foundation

/// A slow socket must never stall engine callbacks. Report the loss on the next delivered event.
@MainActor
final class CLIControlEventQueue {
    enum Update: Sendable { case engine(BrowserCLIEvent), downloads(CLIControlJSONValue), check }
    let stream: AsyncStream<Update>
    private let continuation: AsyncStream<Update>.Continuation
    private var dropped: Int64 = 0

    init(capacity: Int = 64) {
        (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(capacity))
    }

    func push(_ update: Update) {
        if case .dropped = continuation.yield(update) { dropped += 1 }
    }

    func takeDropped() -> Int64 {
        defer { dropped = 0 }
        return dropped
    }

    func finish() { continuation.finish() }
}

@MainActor
final class CLIControlNetworkIdle {
    private var requests = Set<UInt64>()
    private var changed: ContinuousClock.Instant
    private(set) var incomplete = false

    init(now: ContinuousClock.Instant = .now) { changed = now }

    func receive(_ event: BrowserCLIEvent, now: ContinuousClock.Instant = .now) {
        switch event {
        case .network(let phase, let id, _, _, _):
            switch phase {
            case .started, .response:
                if requests.count >= 4096 { incomplete = true }
                else { requests.insert(id) }
            case .finished, .failed: requests.remove(id)
            }
        case .navigation("title"), .console: return
        case .navigation: break
        case .gap, .retired: incomplete = true
        }
        changed = now
    }

    func quiet(at now: ContinuousClock.Instant = .now) -> Bool {
        !incomplete && requests.isEmpty && now >= changed.advanced(by: .milliseconds(500))
    }
}

/// Per-stream correlation. Every redirect restarts authorization for the request
/// ID. Late responses, unattributed subresources and overflow fail closed.
struct CLIRequestDetails {
    let origin: String
    private struct Entry {
        let start: ContinuousClock.Instant
        var fields: [String: CLIControlJSONValue]
    }
    private var entries: [UInt64: Entry] = [:]

    init(origin: String) { self.origin = origin }

    mutating func reset() { entries.removeAll() }

    mutating func project(_ phase: BrowserCLIEvent.Phase, key: UInt64, status: Int,
                          details: BrowserCLINetworkDetails?, now: ContinuousClock.Instant = .now) -> [String: CLIControlJSONValue] {
        if phase == .started {
            entries[key] = nil
            guard entries.count < 4096, let raw = details?.origin, (try? CLIControlLimit.parseOrigin(raw)) == origin,
                  let path = details?.path, path.hasPrefix("/"), !path.contains("?"), !path.contains("#"),
                  path.utf8.count <= 2048, let method = details?.method else { return [:] }
            entries[key] = Entry(start: now, fields: ["method": .string(method), "path": .string(path)])
        }
        guard var entry = entries[key] else { return [:] }
        let duration = entry.start.duration(to: now).components
        entry.fields["elapsedMs"] = .int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000)
        if (100...599).contains(status) { entry.fields["status"] = .int(Int64(status)) }
        if let value = details?.cached { entry.fields["cached"] = .bool(value) }
        if let value = details?.serviceWorker { entry.fields["serviceWorker"] = .bool(value) }
        if let value = details?.bytes { entry.fields["bytes"] = .int(value) }
        if let value = details?.error { entry.fields["error"] = .string(value) }
        entries[key] = phase == .finished || phase == .failed ? nil : entry
        return entry.fields
    }
}

extension CLIControlRouter {
    func watchTab(_ params: CLIControlParams) async throws -> CLIControlJSONValue {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(try timeout(params)))
        let network = try params.bool("network") == true
        let console = try params.bool("console") == true
        let transfers = try params.bool("downloads") == true
        if limit?.origin != nil && (transfers || console) { throw CLIControlLimit.denied }
        let (initial, _) = try await resolveTab(params)
        let detailed = try params.bool("details") == true
        var requests: CLIRequestDetails?
        if detailed {
            guard limit == nil else { throw CLIControlLimit.denied }
            requests = CLIRequestDetails(origin: try CLIControlLimit.parseOrigin(params.required("origin")))
        }
        let id = CLIControlJSONValue.string(initial.tabID.rawValue.uuidString)
        let token = UUID()
        let queue = CLIControlEventQueue()
        let controller = app?.environment?.downloads
        let surface = initial.window.session.surface(for: initial.occurrenceID)
        var sequence: Int64 = 0
        var last: CLIControlJSONValue?
        var native = false
        defer {
            surface?.cliStopObserving(id: token)
            controller?.stopObserving(token)
            queue.finish()
        }

        func checkOrigin() throws {
            guard let requests else { return }
            guard limit == nil, let surface, surface.cliAccess == .allowed,
                  let url = surface.navigationState.committedURL, CLIControlLimit.webOrigin(url) == requests.origin,
                  [surface.currentURL, surface.navigationState.url].compactMap({ $0 }).allSatisfy({
                      CLIControlLimit.webOrigin($0) == requests.origin
                  }) else { throw CLIControlErrorBody(.unauthorized, "Detailed observation requires the current tab origin and unrestricted access.") }
        }
        try checkOrigin()
        if let surface {
            native = try await surface.cliObserve(id: token, network: network, console: console, detailed: detailed) {
                queue.push(.engine($0))
            }
        }
        if !native && (network || console) {
            throw CLIControlErrorBody(.invalidParams, "Network and console events require a live Chromium tab.")
        }
        if transfers {
            var previous = downloads(initial)
            controller?.observeChanges(token) { [weak self] _ in
                guard let self else { return }
                let current = self.downloads(initial)
                if current != previous {
                    previous = current
                    queue.push(.downloads(current["downloads"] ?? []))
                }
            }
        }

        // Only inventory (closure, surface replacement, permission expiry) needs a periodic check.
        let timer = Task { @MainActor in
            while !Task.isCancelled {
                let next = min(deadline, ContinuousClock.now.advanced(by: .milliseconds(native ? 500 : 250)))
                do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
                if ContinuousClock.now >= deadline { queue.finish(); return }
                queue.push(.check)
            }
        }
        defer { timer.cancel() }
        var events = queue.stream.makeAsyncIterator()
        var pending: CLIControlEventQueue.Update? = .check
        while let update = pending {
            try Task.checkCancellation()
            let inventory = try await makeInventory()
            guard let tab = inventory.tabs.first(where: { $0.occurrenceID == initial.occurrenceID && $0.window.id == initial.window.id }) else {
                return ["id": id, "event": "closed", "sequence": .int(sequence + 1)]
            }
            guard limit?.admits(tab) ?? true else { throw CLIControlLimit.denied }
            let live = tab.window.session.surface(for: tab.occurrenceID)
            if live !== surface && native {
                return ["id": id, "event": "detached", "sequence": .int(sequence + 1)]
            }
            try checkOrigin()
            // Detailed mode avoids including the page URL and title on every request.
            var fields = detailed ? ["id": id] : (live.flatMap { Self.pageSummary(tab, $0).objectValue } ?? ["id": id])
            fields["live"] = .bool(live != nil)
            if transfers { fields["downloads"] = downloads(tab)["downloads"] }
            let current = CLIControlJSONValue.object(fields)
            let lost = queue.takeDropped()
            if lost > 0 { requests?.reset() }
            var changed = last != current || lost > 0
            var kind = sequence == 0 ? "initial" : "changed"
            switch update {
            case .check: break
            case .downloads(let rows):
                fields["downloads"] = rows
                kind = "downloads"
                changed = true
            case .engine(let event):
                changed = true
                switch event {
                case .navigation(let phase): fields["navigation"] = .string(phase)
                case .retired: break
                case .console(let level):
                    guard live?.cliAccess == .allowed else { throw BrowserCLIControlError.restrictedPage }
                    kind = "console"
                    fields["console"] = ["level": .string(level)]
                case .network(let phase, let key, let type, let status, let metadata):
                    guard live?.cliAccess == .allowed else { throw BrowserCLIControlError.restrictedPage }
                    kind = "network"
                    var row: [String: CLIControlJSONValue] = ["phase": .string(phase.rawValue),
                        "type": .string(type), "request": .string(String(key, radix: 16))]
                    if (100...599).contains(status) { row["status"] = .int(Int64(status)) }
                    if let extra = requests?.project(phase, key: key, status: status, details: metadata) {
                        row.merge(extra) { _, value in value }
                    }
                    fields["network"] = .object(row)
                case .gap: requests?.reset(); kind = "overflow"
                }
            }
            if changed {
                last = current
                sequence += 1
                fields["event"] = .string(kind)
                fields["sequence"] = .int(sequence)
                fields["source"] = native ? "chromium" : "sampled"
                if lost > 0 { fields["dropped"] = .int(lost) }
                guard let send = CLIControlStream.emit, await send(.object(fields)) else { throw CancellationError() }
            }
            if ContinuousClock.now >= deadline { break }
            pending = await events.next()
        }
        try Task.checkCancellation()
        return ["id": id, "event": "done", "sequence": .int(sequence + 1)]
    }
}
