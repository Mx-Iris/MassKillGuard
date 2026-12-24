import Darwin
import Dispatch
import Foundation
import FoundationToolbox
import os

/// Tells when files come into a directory or leave it.
///
/// The files of the guard are always replaced and never changed in place, so
/// watching the directory is enough. While the directory does not exist, the
/// closest one above it is watched.
///
/// It only does something on its queue, and has to be created and cancelled
/// there.
@Loggable(subsystem: "local.mass-kill-guard")
final class DirectoryWatcher: @unchecked Sendable {
    private let directory: URL
    private let queue: DispatchQueue
    private let onChange: () -> Void
    private var source: (any DispatchSourceFileSystemObject)?
    private var watchedPath = ""

    /// - Parameter onChange: Called on the queue, also once when watching has
    ///   begun. Not every call means that something has changed.
    init(directory: URL, queue: DispatchQueue, onChange: @escaping () -> Void) {
        self.directory = directory
        self.queue = queue
        self.onChange = onChange
        watch()
    }

    func cancel() {
        source?.cancel()
        source = nil
    }

    private func watch() {
        cancel()
        var opened: Int32
        repeat {
            watchedPath = closestExistingPath()
            opened = open(watchedPath, O_EVTONLY)
        } while opened < 0 && errno == ENOENT
        let descriptor = opened
        guard descriptor >= 0 else {
            #log(.error, "cannot watch \(self.watchedPath, privacy: .public), errno \(errno, privacy: .public)")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: queue
        )
        // What has changed before this moment would go unnoticed.
        source.setRegistrationHandler { [weak self] in self?.handleChange() }
        source.setEventHandler { [weak self] in self?.handleChange() }
        source.setCancelHandler { _ = close(descriptor) }
        self.source = source
        source.activate()
    }

    private func handleChange() {
        guard let source else {
            return
        }
        let isGone = !source.data.isDisjoint(with: [.delete, .rename])
        // Something closer to the directory may exist by now.
        if isGone || (watchedPath != directory.path && closestExistingPath() != watchedPath) {
            // This leads here again once it watches.
            watch()
        } else {
            onChange()
        }
    }

    private func closestExistingPath() -> String {
        var candidate = directory
        while candidate.path != "/", !FileManager.default.fileExists(atPath: candidate.path) {
            candidate.deleteLastPathComponent()
        }
        return candidate.path
    }
}
