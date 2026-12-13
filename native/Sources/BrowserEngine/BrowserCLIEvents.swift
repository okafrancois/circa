import Foundation

/// Only detailed subscribers receive this reduced projection. It excludes
/// credentials, queries, fragments, headers and request/response bodies.
public struct BrowserCLINetworkDetails: Decodable, Sendable, Equatable {
    public let origin: String?
    public let path: String?
    public let method: String?
    public let cached: Bool?
    public let serviceWorker: Bool?
    public let bytes: Int64?
    public let error: String?
}

public enum BrowserCLIEvent: Sendable, Equatable {
    case navigation(String)
    case console(String)
    case network(Phase, UInt64, String, Int, details: BrowserCLINetworkDetails? = nil)
    case gap
    case retired

    public enum Phase: String, Sendable { case started, response, finished, failed }
}

/// Allows independent watch and network-idle consumers to share one engine subscription.
@MainActor
public final class BrowserCLIObservers {
    private struct Listener {
        let network: Bool
        let console: Bool
        let detailed: Bool
        let receive: @MainActor (BrowserCLIEvent) -> Void
    }
    private var resourceTypes: [UInt64: String] = [:]
    private var listeners: [UUID: Listener] = [:]
    public init() {}
    public var network: Bool { listeners.values.contains { $0.network } }
    public var console: Bool { listeners.values.contains { $0.console } }
    public var detailed: Bool { listeners.values.contains { $0.detailed } }
    public var isEmpty: Bool { listeners.isEmpty }

    public func add(_ id: UUID, network: Bool, console: Bool, detailed: Bool = false, receive: @escaping @MainActor (BrowserCLIEvent) -> Void) {
        listeners[id] = Listener(network: network, console: console, detailed: detailed && network, receive: receive)
    }

    public func remove(_ id: UUID) {
        listeners[id] = nil
        if !network { resourceTypes.removeAll() }
    }

    public func send(_ event: BrowserCLIEvent) {
        var event = event
        var reduced = event
        if case .network(let phase, let key, let type, let status, let metadata) = event {
            let known = type == "Other" ? resourceTypes[key] ?? type : type
            event = .network(phase, key, known, status, details: metadata)
            reduced = .network(phase, key, known, status)
            if phase == .finished || phase == .failed { resourceTypes[key] = nil }
            else if resourceTypes.count < 4096 { resourceTypes[key] = known }
        }
        for listener in listeners.values {
            switch event {
            case .network, .gap: guard listener.network else { continue }
            case .console: guard listener.console else { continue }
            default: break
            }
            listener.receive(listener.detailed ? event : reduced)
        }
    }
}

public struct BrowserCLIAXResult: Sendable {
    public struct Match: Sendable {
        public let ref: String
        public let role: String
        public let name: String
        public let frame: String?
        public init(ref: String, role: String, name: String, frame: String?) {
            self.ref = ref
            self.role = role
            self.name = name
            self.frame = frame
        }
    }
    public let generation: String?
    public let matches: [Match]
    public let truncated: Bool
    public init(generation: String?, matches: [Match], truncated: Bool) {
        self.generation = generation
        self.matches = matches
        self.truncated = truncated
    }
}
