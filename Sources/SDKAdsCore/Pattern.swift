import Foundation

/// A regular expression that must match the whole value.
struct Pattern {
    private let regex: NSRegularExpression

    init(_ pattern: String) {
        // \A and \z, not ^ and $: in ICU "$" also matches before a final line break,
        // so "token\n" would pass. The patterns are constants of this module.
        regex = try! NSRegularExpression(pattern: "\\A(?:\(pattern))\\z")
    }

    func matches(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        return regex.firstMatch(in: value, options: [], range: range) != nil
    }
}
