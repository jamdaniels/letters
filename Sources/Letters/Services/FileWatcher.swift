import CoreServices
import Foundation

/// Reports changes to files and anywhere inside folders, coalesced by FSEvents. It goes by path, so it also notices when
/// something is replaced, renamed, deleted or created again.
@MainActor
final class FileWatcher {
    let paths: Set<String>
    private let onChange: () -> Void
    private var stream: FSEventStreamRef?

    /// `paths`: without symlinks.
    init(paths: Set<String>, latency: TimeInterval = 0.4, onChange: @escaping () -> Void) {
        self.paths = paths
        self.onChange = onChange
        guard !paths.isEmpty else { return }
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
            // The stream delivers on the main queue.
            MainActor.assumeIsolated { watcher.onChange() }
        }
        // A path can only be that of a file with file events. Watching the root reports renamed folders above it.
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        stream = FSEventStreamCreate(
            nil, callback, &context, Array(paths) as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags)
        )
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    isolated deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
