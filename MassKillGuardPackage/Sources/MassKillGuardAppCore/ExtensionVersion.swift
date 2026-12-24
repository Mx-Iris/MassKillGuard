/// The `CFBundleVersion` of an extension, which is compared number by number.
public struct ExtensionVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    /// The version as it was written.
    public let description: String
    /// Without zeros at the end: 1 and 1.0 are the same version.
    private let numbers: [Int]

    /// - Returns: `nil` when the text is something else than numbers with dots
    ///   between them.
    public init?(_ text: String) {
        var numbers: [Int] = []
        for part in text.split(separator: ".", omittingEmptySubsequences: false) {
            guard part.utf8.allSatisfy((UInt8(ascii: "0") ... UInt8(ascii: "9")).contains), let number = Int(part) else {
                return nil
            }
            numbers.append(number)
        }
        while numbers.last == 0 {
            numbers.removeLast()
        }
        description = text
        self.numbers = numbers
    }

    public static func == (left: ExtensionVersion, right: ExtensionVersion) -> Bool {
        left.numbers == right.numbers
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(numbers)
    }

    public static func < (left: ExtensionVersion, right: ExtensionVersion) -> Bool {
        left.numbers.lexicographicallyPrecedes(right.numbers)
    }
}
