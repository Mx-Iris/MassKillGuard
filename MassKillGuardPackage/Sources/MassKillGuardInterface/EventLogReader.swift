public import Foundation

/// Reads what the guard has written down. Everybody may.
public struct EventLogReader: Sendable {
    public var url: URL

    /// - Parameter url: The file with the latest events.
    public init(url: URL) {
        self.url = url
    }

    /// Where the events go when the file gets too long.
    public var earlierURL: URL {
        url.appendingPathExtension("1")
    }

    /// All events, the oldest first.
    public func events() -> [LoggedEvent] {
        let decoder = Self.decoder
        return [earlierURL, url].flatMap { url in
            ((try? Data(contentsOf: url)) ?? Data()).split(separator: UInt8(ascii: "\n"))
                .compactMap { try? decoder.decode(LoggedEvent.self, from: $0) }
        }
    }

    /// The latest events, the newest first. Only looks at the end of the log.
    ///
    /// - Parameter count: How many to return at most.
    public func latestEvents(_ count: Int) -> [LoggedEvent] {
        let decoder = Self.decoder
        var events: [LoggedEvent] = []
        for url in [url, earlierURL] where events.count < count {
            var rest = (try? Data(contentsOf: url)) ?? Data()
            while events.count < count, !rest.isEmpty {
                let start = rest.lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? rest.startIndex
                let line = rest[start...]
                rest = rest[..<start].dropLast()
                if let event = try? decoder.decode(LoggedEvent.self, from: line) {
                    events.append(event)
                }
            }
        }
        return events
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
