import Foundation

/// A trigger point (ТЗ 4.1 `trigger("after_match_close")`): the app does not choose the format,
/// the format of the placement on the server does.
public enum TriggerSlot {
    public static let adFormatHeader = "X-Ad-Format"

    private static let knownFormats = [
        CodePlacement.bannerFormat, CodePlacement.mrecFormat, CodePlacement.nativeFormat,
        CodePlacement.interstitialFormat, CodePlacement.rewardedFormat, CodePlacement.appOpenFormat,
    ]
    private static let fullscreen: Set<String> = [CodePlacement.interstitialFormat, CodePlacement.rewardedFormat, CodePlacement.appOpenFormat]

    /// The placement's format from the X-Ad-Format header, or nil when it is missing (an older
    /// server, an unknown placement) or not a format the SDK knows.
    public static func adFormat(_ header: String?) -> String? {
        guard let value = header?.trimmed.lowercased(), !value.isEmpty else { return nil }
        return knownFormats.first { $0.lowercased() == value }
    }

    /// Query parameter of a trigger request: the server then answers "none" without recording
    /// anything when the placement's format is not one a trigger shows.
    public static let triggerQuery = ("trigger", "1")

    /// A remembered format a trigger may not show stops asking the server for this long; after
    /// that one request (which the server does not record) checks whether the admin changed it.
    public static let staleAfter: TimeInterval = 3600

    /// The format the SDK asks with before it knows the server's answer: the one remembered for the
    /// key from the last X-Ad-Format (any format), else the single trigger format the app declared,
    /// else Interstitial. `known` is false for that last guess. Check `showable` before asking.
    /// A remembered format that is not `showable` counts only while it is younger than `staleAfter`.
    public static func requestFormat(remembered: String?, rememberedAge: TimeInterval? = nil, declared: [String]) -> (format: String, known: Bool) {
        if let remembered, knownFormats.contains(remembered) {
            let stale = !showable(remembered) && (rememberedAge.map { $0 < 0 || $0 >= staleAfter } ?? true)
            if !stale { return (remembered, true) }
        }
        let declaredFullscreen = declared.filter(fullscreen.contains)
        if declaredFullscreen.count == 1 { return (declaredFullscreen[0], true) }
        return (CodePlacement.interstitialFormat, false)
    }

    /// Whether a trigger point may show `format`: interstitial and app open. A rewarded ad needs
    /// the user's own request, and an embedded format does not fit a full screen.
    public static func showable(_ format: String) -> Bool {
        format == CodePlacement.interstitialFormat || format == CodePlacement.appOpenFormat
    }

    /// The format to show an SDK Ads campaign in, or nil when a trigger must not show it.
    public static func houseFormat(answered: String?, requested: String) -> String? {
        let format = answered ?? requested
        return showable(format) ? format : nil
    }

    /// The format to hand to Appodeal, or nil: a trigger never gives the network a rewarded or
    /// embedded slot either, whatever the server named.
    public static func networkFormat(answered: String?, requested: String) -> String? {
        let format = answered ?? requested
        return showable(format) ? format : nil
    }
}
