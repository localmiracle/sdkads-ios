import Foundation

public enum Ids {
    /// The config id from sdkads.json, trimmed: 8-64 letters, digits, dashes or underscores.
    public static func requireConfigId(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8...64).contains(value.count), value.unicodeScalars.allSatisfy(isIdScalar) else {
            throw BootstrapError("Invalid configId")
        }
        return value
    }

    private static func isIdScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "A"..."Z", "a"..."z", "0"..."9", "_", "-": return true
        default: return false
        }
    }
}

/// True if `host` is the SDK Ads edge zone `apex` or one of its subdomains.
public func isEdgeHost(_ host: String, apex: String) -> Bool {
    let h = trimDots(host.lowercased())
    let a = trimDots(apex.lowercased())
    if h.isEmpty || a.isEmpty { return false }
    return h == a || h.hasSuffix("." + a)
}

func trimDots(_ value: String) -> String {
    var text = Substring(value)
    while text.hasPrefix(".") { text = text.dropFirst() }
    while text.hasSuffix(".") { text = text.dropLast() }
    return String(text)
}
