import Foundation

/// How SDK Ads is built into the app, sent to POST /api/v1/sdk-status so the admin can warn
/// about an outdated SDK or a missing Appodeal. Values that the server would reject are
/// dropped here, so a strange Appodeal build never blocks the report.
public struct SdkStatus: Equatable {
    public static let maxNetworks = 64
    private static let sdkVersionPattern = Pattern("[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}(-[A-Za-z0-9.]{1,16})?")
    private static let appodealVersionPattern = Pattern("[A-Za-z0-9._+-]{1,32}")
    private static let networkNamePattern = Pattern("[a-z0-9][a-z0-9_.-]{0,47}")

    public let sdkVersion: String
    public let appodealPresent: Bool
    public let appodealVersion: String?
    public let appodealNetworks: [String]
    /// Whether Appodeal has finished initializing. Appodeal knows its ad networks only after that,
    /// so a status taken earlier has no networks and the server must not read it as "no adapters".
    /// Nil when Appodeal is not in the app.
    public let appodealInitialized: Bool?
    /// Networks the SDK can ask without Appodeal: their adapters are in the build (`EventSource`).
    public let adapters: [String]

    /// Throws if `sdkVersion` does not look like 1.2.3: that is a bug in the SDK, not in the app.
    public static func create(
        sdkVersion: String,
        appodealPresent: Bool,
        appodealVersion: String?,
        appodealNetworks: [String],
        appodealInitialized: Bool = true,
        adapters: [String] = []
    ) throws -> SdkStatus {
        guard sdkVersionPattern.matches(sdkVersion) else { throw BootstrapError("SDK version must look like 1.2.3") }
        guard appodealPresent else {
            return SdkStatus(sdkVersion: sdkVersion, appodealPresent: false, appodealVersion: nil, appodealNetworks: [], appodealInitialized: nil, adapters: adapters.sorted())
        }
        let version = appodealVersion?.trimmed
        var seen = Set<String>()
        let networks = appodealNetworks
            .map { $0.trimmed.lowercased() }
            .filter { networkNamePattern.matches($0) && seen.insert($0).inserted }
            .sorted()
        return SdkStatus(
            sdkVersion: sdkVersion,
            appodealPresent: true,
            appodealVersion: version.flatMap { appodealVersionPattern.matches($0) ? $0 : nil },
            // Before initialization Appodeal lists no networks, so none are sent.
            appodealNetworks: appodealInitialized ? Array(networks.prefix(maxNetworks)) : [],
            appodealInitialized: appodealInitialized,
            adapters: adapters.sorted()
        )
    }

    /// The request body.
    public func fields() -> [String: Any] {
        var fields: [String: Any] = [
            "platform": "ios",
            "sdk_version": sdkVersion,
            "appodeal_present": appodealPresent,
            "appodeal_networks": appodealNetworks,
            "adapters": adapters,
        ]
        if let appodealVersion { fields["appodeal_version"] = appodealVersion }
        if let appodealInitialized { fields["appodeal_initialized"] = appodealInitialized }
        return fields
    }

    /// Same value for the same status; used to skip sending an unchanged status again.
    public func fingerprint() -> String {
        let initialized = appodealInitialized.map { $0 ? "true" : "false" } ?? "null"
        return [sdkVersion, appodealPresent ? "true" : "false", appodealVersion ?? "", initialized, appodealNetworks.joined(separator: ","), adapters.joined(separator: ",")]
            .joined(separator: "|")
    }
}
