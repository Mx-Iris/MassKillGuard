import Darwin
import Dispatch
import Foundation
import FoundationToolbox
import os

/// Tells when a file changes, or when files come into a directory or leave it.
///
/// The guard always replaces its files, which the directory notices. Whoever
/// corrects one by hand may write into it instead, and only the file itself
/// notices that. While there is nothing at the URL, the closest directory above
/// it is watched.
///
/// It only does something on its queue, and has to be created and cancelled
/// there.
@Loggable(subsystem: "local.mass-kill-guard")
final class FileWatcher: @unchecked Sendable {
    /// Tells a file from another one that has taken its place.
    private struct FileIdentity: Equatable {
        var device: dev_t
        var number: ino_t
    }

    private let url: URL
    private let queue: DispatchQueue
    private let retryDelay: TimeInterval
    private let openPath: (String) -> Int32
    private let onChange: () -> Void
    private var source: (any DispatchSourceFileSystemObject)?
    private var watchedPath = ""
    private var watchedFile: FileIdentity?
    /// Tries again to watch after that has failed.
    private var retry: DispatchWorkItem?
    private var hasFailed = false

    /// - Parameters:
    ///   - retryDelay: Seconds until it tries again when it cannot watch.
    ///   - openPath: Opens a file like `open`.
    ///   - onChange: Called on the queue, also once when watching has begun. Not
    ///     every call means that something has changed.
    init(
        url: URL, queue: DispatchQueue, retryDelay: TimeInterval = 5,
        openPath: @escaping (String) -> Int32 = { open($0, O_EVTONLY) }, onChange: @escaping () -> Void
    ) {
        self.url = url
        self.queue = queue
        self.retryDelay = retryDelay
        self.openPath = openPath
        self.onChange = onChange
        watch()
    }

    func cancel() {
        retry?.cancel()
        retry = nil
        source?.cancel()
        source = nil
    }

    /// Goes on with what is at the URL by now, if that is something else. The
    /// file that was watched does not always notice that it was replaced.
    func follow() {
        if source != nil, !isWatchingRightFile {
            watch()
        }
    }

    private func watch() {
        cancel()
        var opened: Int32
        repeat {
            watchedPath = closestExistingPath()
            opened = openPath(watchedPath)
        } while opened < 0 && errno == ENOENT
        let failure = errno
        let descriptor = opened
        guard descriptor >= 0 else {
            if !hasFailed {
                #log(.error, "cannot watch \(self.watchedPath, privacy: .public) yet, errno \(failure, privacy: .public)")
            }
            hasFailed = true
            let retry = DispatchWorkItem { [weak self] in self?.watch() }
            self.retry = retry
            queue.asyncAfter(deadline: .now() + retryDelay, execute: retry)
            return
        }
        hasFailed = false
        var status = stat()
        watchedFile = fstat(descriptor, &status) == 0 ? FileIdentity(device: status.st_dev, number: status.st_ino) : nil
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .attrib, .delete, .rename], queue: queue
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
        // Something closer to the URL may exist by now.
        if isGone || !isWatchingRightFile {
            // This leads here again once it watches.
            watch()
        } else {
            onChange()
        }
    }

    private var isWatchingRightFile: Bool {
        let path = closestExistingPath()
        var status = stat()
        guard path == watchedPath, stat(path, &status) == 0 else {
            return false
        }
        return FileIdentity(device: status.st_dev, number: status.st_ino) == watchedFile
    }

    private func closestExistingPath() -> String {
        var candidate = url
        while candidate.path != "/", !FileManager.default.fileExists(atPath: candidate.path) {
            candidate.deleteLastPathComponent()
        }
        return candidate.path
    }
}
