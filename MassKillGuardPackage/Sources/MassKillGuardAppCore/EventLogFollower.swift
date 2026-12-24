import Darwin
import Foundation
import MassKillGuardInterface

/// Reads the log of the guard bit by bit, and nothing twice: from its end back to
/// its beginning, and whatever is added meanwhile.
///
/// The log is made of two files. When the latest one gets too long, it takes the
/// place of the earlier one, and a new one begins.
struct EventLogFollower: Sendable {
    /// What one step has found.
    struct Step: Equatable, Sendable {
        /// Whether nothing counts any more that earlier steps have found, because
        /// the files are different ones.
        var isStartingOver = false
        /// How many of the oldest events that were read are not in the log any more.
        var droppedCount = 0
        /// What was added since the last step, the newest first.
        var newerEvents: [LoggedEvent] = []
        /// What comes before everything that was read so far, the newest first.
        var earlierEvents: [LoggedEvent] = []
    }

    /// Tells a file from another one that has taken its place.
    private struct FileIdentity: Equatable, Sendable {
        var device: dev_t
        var number: ino_t
    }

    /// The part of a file that was read. It begins and ends between two lines.
    private struct Section: Sendable {
        var file: FileIdentity
        var start: Int
        var end: Int
        var eventCount = 0
    }

    private let reader: EventLogReader
    private var latest: Section?
    private var earlier: Section?

    init(url: URL) {
        reader = EventLogReader(url: url)
    }

    /// Whether everything up to the beginning of the log was read.
    var isComplete: Bool {
        (latest?.start ?? 0) == 0 && (earlier?.start ?? 0) == 0
    }

    /// Reads what is new, and then a part of what comes before.
    ///
    /// - Parameter byteCount: How much to read of what comes before. It is more
    ///   when a single line is longer. With 0 only new events are read.
    mutating func advance(readingBack byteCount: Int) -> Step {
        var step = Step()
        let latestFile = LogFile(reader.url)
        var earlierFile = LogFile(reader.earlierURL)
        if let latestFile, earlierFile?.identity == latestFile.identity {
            // It has moved there just now. The next step deals with that.
            earlierFile = nil
        }

        if let latest, let latestFile, latestFile.continues(latest) {
            step.newerEvents = latestFile.readForward(&self.latest)
        } else if let latest, let earlierFile, earlierFile.continues(latest) {
            step.droppedCount = earlier?.eventCount ?? 0
            earlier = latest
            step.newerEvents = earlierFile.readForward(&earlier)
            // There may be no new file yet.
            self.latest = latestFile.map { Section(file: $0.identity, start: 0, end: 0) }
            step.newerEvents = (latestFile?.readForward(&self.latest) ?? []) + step.newerEvents
        } else if latest == nil, let earlier, let earlierFile, earlierFile.continues(earlier) {
            latest = latestFile.map { Section(file: $0.identity, start: 0, end: 0) }
            step.newerEvents = latestFile?.readForward(&latest) ?? []
        } else {
            step.isStartingOver = latest != nil || earlier != nil
            latest = latestFile?.emptySectionAtEnd
            earlier = earlierFile?.emptySectionAtEnd
        }

        if byteCount > 0 {
            if (latest?.start ?? 0) > 0 {
                step.earlierEvents = Self.readBack(byteCount, in: latestFile, &latest)
            } else if (earlier?.start ?? 0) > 0 {
                step.earlierEvents = Self.readBack(byteCount, in: earlierFile, &earlier)
            }
        }
        return step
    }

    private static func readBack(_ byteCount: Int, in file: LogFile?, _ section: inout Section?) -> [LoggedEvent] {
        guard let file, file.identity == section?.file else {
            // Nobody can read the rest any more.
            section?.start = 0
            return []
        }
        return file.readBack(byteCount, &section)
    }

    /// A file that stays the same one while a step reads it, even if it gets
    /// another name.
    private struct LogFile {
        let identity: FileIdentity
        private let handle: FileHandle
        private let size: Int

        /// - Returns: `nil` when there is no such file.
        init?(_ url: URL) {
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                return nil
            }
            var status = stat()
            guard fstat(handle.fileDescriptor, &status) == 0 else {
                return nil
            }
            identity = FileIdentity(device: status.st_dev, number: status.st_ino)
            self.handle = handle
            size = Int(status.st_size)
        }

        /// Whether the section was read from this file, which only ever grows.
        func continues(_ section: Section) -> Bool {
            section.file == identity && size >= section.end
        }

        /// The place after the last complete line. The guard may be in the middle
        /// of the next one.
        var emptySectionAtEnd: Section {
            let blockSize = 65536
            var end = size
            while end > 0 {
                let start = max(end - blockSize, 0)
                if let position = read(start ..< end).lastIndex(of: Self.newline) {
                    return Section(file: identity, start: start + position + 1, end: start + position + 1)
                }
                end = start
            }
            return Section(file: identity, start: 0, end: 0)
        }

        /// Reads everything after a section and makes it longer.
        ///
        /// - Returns: The events, the newest first.
        func readForward(_ section: inout Section?) -> [LoggedEvent] {
            guard let end = section?.end, size > end else {
                return []
            }
            let data = read(end ..< size)
            guard let position = data.lastIndex(of: Self.newline) else {
                return []
            }
            let events = Self.events(in: data[...position])
            section?.end += position + 1
            section?.eventCount += events.count
            return events
        }

        /// Reads some complete lines before a section and makes it longer.
        ///
        /// - Returns: The events, the newest first.
        func readBack(_ byteCount: Int, _ section: inout Section?) -> [LoggedEvent] {
            guard let end = section?.start else {
                return []
            }
            var start = end
            var data = Data()
            var firstLine = 0
            repeat {
                // Twice as much each time as long as there is no complete line.
                start = max(end - max(byteCount, 2 * (end - start)), 0)
                data = read(start ..< end)
                // Without that the first line would be the end of a longer one.
                firstLine = start == 0 ? 0 : data.firstIndex(of: Self.newline).map { $0 + 1 } ?? data.count
            } while start > 0 && firstLine == data.count && !data.isEmpty
            let events = Self.events(in: data[firstLine...])
            section?.start = data.isEmpty ? 0 : start + firstLine
            section?.eventCount += events.count
            return events
        }

        private static let newline = UInt8(ascii: "\n")

        /// - Returns: The bytes, with indices from 0, or nothing when they cannot
        ///   all be read.
        private func read(_ range: Range<Int>) -> Data {
            guard (try? handle.seek(toOffset: UInt64(range.lowerBound))) != nil,
                  let data = try? handle.read(upToCount: range.count), data.count == range.count else {
                return Data()
            }
            return data
        }

        /// The events in complete lines, the newest first. A line that cannot be
        /// understood is left out.
        private static func events(in lines: Data) -> [LoggedEvent] {
            let decoder = EventLogReader.decoder
            return lines.split(separator: newline).reversed().compactMap { try? decoder.decode(LoggedEvent.self, from: $0) }
        }
    }
}
