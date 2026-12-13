import Foundation
import LettersCore

struct SessionSavingDisabledError: LocalizedError {
    var errorDescription: String? { "Letters isn’t saving the session because the previous one couldn’t be restored." }
}

/// Debounced session persistence. Snapshots are taken on the main actor; encoding and writing run in order on a
/// serial background queue. Failures are reported once until a save succeeds again.
@MainActor
final class SessionAutosaver {
    let url: URL
    /// False when saving would replace a damaged session that couldn't be preserved.
    let isEnabled: Bool
    var onFailure: ((any Error) -> Void)?

    private let snapshot: () -> SessionData
    private let debounce: Duration
    private let queue = DispatchQueue(label: "letters.session-save", qos: .utility)
    private var pending: Task<Void, Never>?
    private var failureReported = false

    init(
        url: URL,
        isEnabled: Bool = true,
        debounce: Duration = .seconds(LettersDefaults.autosaveDebounceSeconds),
        snapshot: @escaping () -> SessionData
    ) {
        self.url = url
        self.isEnabled = isEnabled
        self.debounce = debounce
        self.snapshot = snapshot
    }

    func schedule() {
        guard isEnabled else { return }
        pending?.cancel()
        pending = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard isEnabled else { return }
        pending?.cancel()
        pending = nil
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
        pending?.cancel()
        pending = nil
        let session = snapshot()
        let url = url
        try queue.sync { try SessionStore.save(session, to: url) }
        failureReported = false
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
