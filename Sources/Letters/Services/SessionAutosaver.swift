import Foundation
import LettersCore

struct SessionSavingDisabledError: LocalizedError {
    var errorDescription: String? { "Letters isn’t saving the session because the previous one couldn’t be restored." }
}

/// Debounced session persistence, never postponed longer than `maxDelay`. Snapshots are taken on the main actor;
/// encoding and writing run in order on a serial background queue. Failures are reported once until a save
/// succeeds again.
@MainActor
final class SessionAutosaver {
    private let url: URL
    /// False when saving would replace a damaged session that couldn't be preserved.
    private var isEnabled: Bool
    var onFailure: ((any Error) -> Void)?

    private let snapshot: () -> SessionData
    private let debounce: Duration
    private let maxDelay: Duration
    private let queue = DispatchQueue(label: "letters.session-save", qos: .utility)
    private var pending: Task<Void, Never>?
    /// When the oldest unsaved change must be written.
    private var deadline: ContinuousClock.Instant?
    private var failureReported = false

    init(
        url: URL,
        isEnabled: Bool = true,
        debounce: Duration = .seconds(LettersDefaults.autosaveDebounceSeconds),
        maxDelay: Duration = .seconds(LettersDefaults.autosaveMaxDelaySeconds),
        snapshot: @escaping () -> SessionData
    ) {
        self.url = url
        self.isEnabled = isEnabled
        self.debounce = debounce
        self.maxDelay = maxDelay
        self.snapshot = snapshot
    }

    func schedule() {
        guard isEnabled else { return }
        pending?.cancel()
        let now = ContinuousClock.now
        let deadline = deadline ?? now + maxDelay
        self.deadline = deadline
        let fireTime = min(now + debounce, deadline)
        pending = Task { [weak self] in
            try? await Task.sleep(until: fireTime)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard isEnabled else { return }
        cancelPending()
        let session = snapshot()
        let url = url
        queue.async { [weak self] in
            let result = Result { try SessionStore.save(session, to: url) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finished(result) }
            }
        }
    }

    /// Saves now and reports a failure even if one was already reported.
    func retry() {
        failureReported = false
        saveNow()
    }

    /// Writes the current state synchronously, after any queued saves (e.g. before quitting).
    func flush() throws {
        guard isEnabled else { throw SessionSavingDisabledError() }
        cancelPending()
        let session = snapshot()
        let url = url
        try queue.sync { try SessionStore.save(session, to: url) }
        failureReported = false
    }

    /// Deletes the session and stops saving, once its window is closed for good.
    func discard() {
        cancelPending()
        guard isEnabled else { return }  // a damaged session without a copy
        isEnabled = false
        queue.sync { SessionStore.remove(at: url) }
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
        deadline = nil
    }

    private func finished(_ result: Result<Void, any Error>) {
        switch result {
        case .success:
            failureReported = false
        case .failure(let error):
            guard !failureReported else { return }
            failureReported = true
            onFailure?(error)
        }
    }
}
