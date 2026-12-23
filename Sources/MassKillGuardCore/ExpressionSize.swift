/// Estimates how large a regular expression gets when it is compiled.
///
/// The C library writes repetitions out: `((a{255}){255}){255}` becomes 16
/// million characters and takes gigabytes. When parts can be left out, as in
/// `(a?){500}`, time and memory even grow with the square of the size. Anybody
/// can pass such a pattern to `pkill`, and the guard runs as root, so it has to
/// look before it compiles.
enum ExpressionSize {
    /// The largest size worth compiling, for all patterns of a command
    /// together. At worst it takes a quarter of a second and 15 megabytes.
    static let limit = 1000

    /// The number of characters after all repetitions are written out.
    static func estimate(_ pattern: String) -> Int {
        // The sizes of the groups that are open, and of what stands last in
        // each, which is what a repetition applies to.
        var groups: [(total: Int, last: Int)] = [(0, 0)]
        func add(_ size: Int) {
            groups[groups.count - 1].total = groups[groups.count - 1].total.addingReportingOverflow(size).partialValue
            groups[groups.count - 1].last = size
        }
        var rest = Array(pattern)[...]
        while let character = rest.popFirst() {
            switch character {
            case "\\":
                _ = rest.popFirst()
                add(1)
            case "[":
                // A bracket directly at the beginning belongs to the set.
                if rest.first == "^" { rest.removeFirst() }
                if rest.first == "]" { rest.removeFirst() }
                rest = rest.drop { $0 != "]" }.dropFirst()
                add(1)
            case "(":
                groups.append((0, 0))
            case ")" where groups.count > 1:
                add(groups.removeLast().total)
            case "{":
                let bounds = rest.prefix { $0 != "}" }
                rest = rest.dropFirst(bounds.count + 1)
                let count = bounds.split(separator: ",").compactMap { Int(String($0)) }.max() ?? 1
                let last = groups[groups.count - 1].last
                let (size, isTooLarge) = last.multipliedReportingOverflow(by: max(count, 1))
                guard !isTooLarge, size <= limit else {
                    return .max
                }
                groups[groups.count - 1].total += size - last
                groups[groups.count - 1].last = size
            default:
                add(1)
            }
            guard groups[groups.count - 1].total <= limit else {
                return .max
            }
        }
        return groups.reduce(0) { $0 + $1.total }
    }
}
