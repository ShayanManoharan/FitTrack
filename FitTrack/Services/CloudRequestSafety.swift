import Foundation
import Network

/// A connectivity hint, not a guarantee that Firebase can be reached.
/// Cloud requests also have a deadline for failures after a request starts.
nonisolated final class NetworkAvailability: @unchecked Sendable {
    static let shared = NetworkAvailability()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var available = true

    var isAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return available
    }

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.lock()
            self.available = path.status == .satisfied
            self.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "FitTrack.connectivity"))
    }

    deinit { monitor.cancel() }
}

nonisolated enum CloudRequestError: LocalizedError {
    case offline, timedOut

    var errorDescription: String? {
        switch self {
        case .offline:
            "You're offline. Local plans and workout progress remain available. Reconnect and retry."
        case .timedOut:
            "The cloud request could not be confirmed. Local progress is kept. Reconnect and retry or refresh; a pending cloud change may finish later."
        }
    }
}

/// Releases the UI after a stalled request and rejects callbacks from an older attempt.
/// This does not cancel writes already queued internally by the Firebase SDK.
@MainActor
final class CloudRequestDeadline {
    private var token: UUID?
    private var task: Task<Void, Never>?

    func start(after timeout: Duration, onTimeout: @escaping () -> Void) -> UUID {
        task?.cancel()
        let id = UUID()
        token = id
        task = Task { [weak self] in
            do { try await Task.sleep(for: timeout) }
            catch { return }
            guard let self, self.token == id else { return }
            self.token = nil
            self.task = nil
            onTimeout()
        }
        return id
    }

    func finish(_ id: UUID) -> Bool {
        guard token == id else { return false }
        token = nil
        task?.cancel()
        task = nil
        return true
    }

    deinit { task?.cancel() }
}
