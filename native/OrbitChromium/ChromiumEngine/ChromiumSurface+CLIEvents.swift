import BrowserEngine
import Foundation
import OrbitChromiumBridge

extension ChromiumSurface {
    public func cliObserve(id: UUID, network: Bool, console: Bool, detailed: Bool,
                           receive: @escaping @MainActor (BrowserCLIEvent) -> Void) async throws -> Bool {
        guard !isDisposed, isBrowserCreated, webContent == nil else { return false }
        if network || console { try await cliRequireWebDocument() }
        cliObservers.add(id, network: network, console: console, detailed: detailed, receive: receive)
        do {
            guard ACRSetCLIObservation(token, cliObservers.detailed ? 2 : (cliObservers.network ? 1 : 0), cliObservers.console ? 1 : 0) != 0 else {
                throw BrowserCLIControlError.unavailable("Cannot attach tab observer")
            }
            if network {
                // Repeated enable is idempotent. Await the acknowledgement for each new subscriber.
                let (ok, _) = await devToolsCall("Network.enable",
                    params: #"{"maxTotalBufferSize":0,"maxResourceBufferSize":0,"maxPostDataSize":0}"#, wakesPage: false)
                try Task.checkCancellation()
                guard ok else { throw BrowserCLIControlError.unavailable("Network events unavailable") }
                try cliRequireControllableDocument()
            }
            return true
        } catch {
            cliStopObserving(id: id)
            throw error
        }
    }

    public func cliStopObserving(id: UUID) {
        let hadNetwork = cliObservers.network
        cliObservers.remove(id)
        guard !isDisposed, isBrowserCreated else { return }
        _ = ACRSetCLIObservation(token, cliObservers.detailed ? 2 : (cliObservers.network ? 1 : 0), cliObservers.console ? 1 : 0)
        if hadNetwork && !cliObservers.network {
            // Cleanup must work even when the owning socket task has already been cancelled.
            _ = ACRExecuteDevToolsMethod(token, "Network.disable", "{}")
        }
    }

    func cliReceiveDiagnostic(_ event: ChromiumEvent, detail: String) {
        guard !cliObservers.isEmpty, webContent == nil, !isDisposed, cliAccess == .allowed else { return }
        if let phase = BrowserCLIEvent.Phase(rawValue: detail) {
            let metadata = event.payload.flatMap { try? JSONDecoder().decode(BrowserCLINetworkDetails.self, from: $0) }
            cliObservers.send(.network(phase, event.requestID, event.title ?? "Other", Int(event.value), details: metadata))
        } else if detail == "gap" {
            cliObservers.send(.gap)
        } else if ["debug", "info", "warning", "error"].contains(detail) {
            cliObservers.send(.console(detail))
        }
    }

    func cliReceiveNavigation(_ event: ChromiumEvent) {
        switch event.kind {
        case ACR_EVENT_LOADING: cliObservers.send(.navigation(event.value == 1 ? "loading" : "settled"))
        case ACR_EVENT_DOCUMENT: cliObservers.send(.navigation("committed"))
        case ACR_EVENT_ADDRESS: cliObservers.send(.navigation(event.value == 1 ? "sameDocument" : "address"))
        case ACR_EVENT_TITLE: cliObservers.send(.navigation("title"))
        case ACR_EVENT_LOAD_END: cliObservers.send(.navigation("loaded"))
        case ACR_EVENT_LOAD_ERROR: cliObservers.send(.navigation("failed"))
        case ACR_EVENT_CLOSED: cliObservers.send(.retired)
        default: break
        }
    }
}
