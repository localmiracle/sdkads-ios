import Foundation

/// The signed document the app downloads from its own site: where the SDK Ads edge is and the token to use there.
public struct BootstrapDocument: Equatable {
    public let version: Int64
    public let bundleId: String
    public let appId: String
    public let endpoint: String
    public let accessToken: String
    public let ownershipToken: String
    public let issuedAt: Int64
    public let expiresAt: Int64
}

public struct BootstrapError: Error, Equatable, CustomStringConvertible {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }
}

public enum BootstrapVerifier {
    private static let excludedKeys: Set<String> = ["sig", "alg", "pk"]
    public static let maxDocumentBytes = 16_384

    /// Checks the Ed25519 signature against the key pinned in the app, the expiry, the bundle id
    /// and that the endpoint is on the SDK Ads edge zone. Throws `BootstrapError` otherwise.
    public static func verify(
        json: String,
        pinnedPublicKey: String,
        now: Int64,
        expectedBundleId: String?,
        edgeApex: String
    ) throws -> BootstrapDocument {
        guard json.utf8.count <= maxDocumentBytes else { throw BootstrapError("Bootstrap document is too large") }
        let fields: [String: JsonPrimitive]
        do {
            fields = try CanonicalJson.parseObject(json)
        } catch {
            throw BootstrapError("Malformed bootstrap document")
        }
        guard case .string("Ed25519")? = fields["alg"] else { throw BootstrapError("Unsupported bootstrap algorithm") }
        guard case .string(let signatureText)? = fields["sig"] else { throw BootstrapError("Missing bootstrap signature") }

        let payload = fields.filter { !excludedKeys.contains($0.key) }
        guard let publicKey = Base64Url.decode(pinnedPublicKey.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw BootstrapError("Invalid pinned public key")
        }
        guard let signature = Base64Url.decode(signatureText),
              Ed25519.verify(publicKey: publicKey, message: CanonicalJson.payloadBytes(payload), signature: signature) else {
            throw BootstrapError("Invalid bootstrap signature")
        }

        let document = try documentFrom(payload)
        guard document.expiresAt > now else { throw BootstrapError("Bootstrap document expired") }
        if let expected = expectedBundleId?.trimmingCharacters(in: .whitespacesAndNewlines), !expected.isEmpty, document.bundleId != expected {
            throw BootstrapError("Bundle id mismatch")
        }
        guard let host = URL(string: document.endpoint)?.host, isEdgeHost(host, apex: edgeApex) else {
            throw BootstrapError("Unexpected endpoint host")
        }
        return document
    }

    private static func documentFrom(_ fields: [String: JsonPrimitive]) throws -> BootstrapDocument {
        func string(_ key: String) -> String {
            if case .string(let value)? = fields[key] { return value.trimmingCharacters(in: .whitespacesAndNewlines) }
            return ""
        }
        func integer(_ key: String) throws -> Int64 {
            guard case .integer(let value)? = fields[key] else { throw BootstrapError("Missing integer field \(key)") }
            return value
        }

        var endpoint = string("ep")
        while endpoint.hasSuffix("/") { endpoint.removeLast() }
        guard endpoint.hasPrefix("https://") else { throw BootstrapError("Endpoint must be HTTPS") }
        let accessToken = string("bat")
        let bundleId = string("bid")
        guard !accessToken.isEmpty, !bundleId.isEmpty else { throw BootstrapError("Incomplete bootstrap document") }
        return BootstrapDocument(
            version: try integer("v"),
            bundleId: bundleId,
            appId: string("pid"),
            endpoint: endpoint,
            accessToken: accessToken,
            ownershipToken: string("own"),
            issuedAt: try integer("iat"),
            expiresAt: try integer("exp")
        )
    }
}
