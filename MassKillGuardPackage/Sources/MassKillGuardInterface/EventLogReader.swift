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

    /// Reads single lines of the log.
    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
