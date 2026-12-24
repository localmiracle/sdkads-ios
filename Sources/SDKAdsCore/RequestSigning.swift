import CryptoKit
import Foundation

/// Signs every SDK request to the SDK Ads server (ТЗ 9.3): HMAC-SHA256 with the app's bootstrap
/// access token over the method, path, canonical query, time, nonce, device flags and the body
/// hash. The token itself is not sent, so a captured request cannot be replayed with other
/// parameters or reused for another app.
public enum RequestSigning {
    public static let version = "v1"

    public static let appHeader = "X-SDK-App"
    public static let timeHeader = "X-SDK-Time"
    public static let nonceHeader = "X-SDK-Nonce"
    public static let emulatorHeader = "X-SDK-Emulator"
    public static let vpnHeader = "X-SDK-Vpn"
    public static let signatureHeader = "X-SDK-Signature"

    /// RFC 3986 encoding of the UTF-8 bytes: unreserved characters stay, everything else is %XX upper case.
    public static func encode(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.utf8.count)
        for byte in value.utf8 {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"):
                result.unicodeScalars.append(Unicode.Scalar(byte))
            default:
                result += String(format: "%%%02X", byte)
            }
        }
        return result
    }

    /// The query parameters (decoded, as the SDK put them in) encoded, sorted by name then value,
    /// joined with &. Empty without parameters.
    public static func canonicalQuery(_ pairs: [(String, String)]) -> String {
        pairs.map { (encode($0.0), encode($0.1)) }
            .sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "&")
    }

    /// The signed text: one value per line, no line break at the end.
    public static func base(method: String, path: String, query: [(String, String)], time: Int64, nonce: String, emulator: Bool, vpn: Bool, body: Data) -> String {
        [
            version,
            method.uppercased(),
            path,
            canonicalQuery(query),
            String(time),
            nonce,
            emulator ? "1" : "0",
            vpn ? "1" : "0",
            hex(SHA256.hash(data: body)),
        ].joined(separator: "\n")
    }

    public static func signature(key: String, base: String) -> String {
        hex(HMAC<SHA256>.authenticationCode(for: Data(base.utf8), using: SymmetricKey(data: Data(key.utf8))))
    }

    /// The headers of a signed request.
    public static func headers(appId: String, key: String, method: String, path: String, query: [(String, String)], body: Data,
                               time: Int64, nonce: String, emulator: Bool, vpn: Bool) -> [String: String] {
        let text = base(method: method, path: path, query: query, time: time, nonce: nonce, emulator: emulator, vpn: vpn, body: body)
        return [
            appHeader: appId,
            timeHeader: String(time),
            nonceHeader: nonce,
            emulatorHeader: emulator ? "1" : "0",
            vpnHeader: vpn ? "1" : "0",
            signatureHeader: signature(key: key, base: text),
        ]
    }

    /// 32 lowercase hex digits, random per request.
    public static func nonce(_ uuid: UUID = UUID()) -> String {
        uuid.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    private static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Whether a VPN is up, from the interface names of the system proxy settings' `__SCOPED__`
/// dictionary (utun, tun, tap, ppp, ipsec).
public enum VpnInterfaces {
    private static let markers = ["tap", "tun", "ppp", "ipsec", "utun"]

    public static func active(scopedInterfaces: [String]) -> Bool {
        scopedInterfaces.contains { name in
            let lower = name.lowercased()
            return markers.contains { lower.contains($0) }
        }
    }
}

/// The difference between the server's clock and the device's: the server refuses a signature
/// more than 300 s away from its time and names its time in `serverTimeHeader`; later
/// signatures use the device time corrected by it. Thread-safe, in memory only.
public final class SigningClock {
    public static let serverTimeHeader = "X-SDK-Server-Time"

    private let lock = NSLock()
    private var offset: Int64 = 0

    public init() {}

    /// The X-SDK-Time of a request made at `now`.
    public func signingTime(now: Date) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return Int64(now.timeIntervalSince1970.rounded(.down)) + offset
    }

    /// Takes the server's time from a refusal; true when it was a valid time and the request
    /// should be signed again.
    public func adjust(serverTime header: String?, now: Date) -> Bool {
        guard let value = header?.trimmed, !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
              value.utf8.count <= 12, let serverTime = Int64(value), serverTime > 0 else { return false }
        lock.lock()
        offset = serverTime - Int64(now.timeIntervalSince1970.rounded(.down))
        lock.unlock()
        return true
    }
}
