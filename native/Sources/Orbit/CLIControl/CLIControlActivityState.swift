import Combine
import Foundation

/// Whether a command-line client is acting on the browser right now, for the window indicator.
///
/// Requests that change something or look into a page count (`CLIControlRouter.raisesIndicator`). The indicator stays up while any of them runs and for
/// `lingerDuration` after the last one ends, so a burst of commands shows one steady pill.
@MainActor
final class CLIControlActivityState: ObservableObject {
    @Published private(set) var isVisible = false
    @Published private(set) var callerName: String?
    @Published private(set) var activeMutatingCount = 0

    var lingerDuration: Duration = .seconds(3)
    /// Called when the user asks to stop control from the indicator.
    var onStop: (() -> Void)?

    private var activeTokens: Set<UUID> = []
    private var lingerTask: Task<Void, Never>?

    func beginMutation(caller: String) -> UUID {
        let token = UUID()
        activeTokens.insert(token)
        activeMutatingCount = activeTokens.count
        lingerTask?.cancel()
        lingerTask = nil
        callerName = caller
        isVisible = true
        return token
    }

    /// Idempotent per token; a token cleared by `reset()` is ignored.
    func endMutation(token: UUID) {
        guard activeTokens.remove(token) != nil else { return }
        activeMutatingCount = activeTokens.count
        guard activeTokens.isEmpty else { return }
        lingerTask?.cancel()
        let duration = lingerDuration
        lingerTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, activeTokens.isEmpty else { return }
            isVisible = false
            callerName = nil
            lingerTask = nil
        }
    }

    /// Hides the indicator at once and forgets running requests.
    func reset() {
        lingerTask?.cancel()
        lingerTask = nil
        activeTokens.removeAll()
        activeMutatingCount = 0
        isVisible = false
        callerName = nil
    }

    /// The indicator's Stop button.
    func stopRequested() {
        reset()
        onStop?()
    }
}
