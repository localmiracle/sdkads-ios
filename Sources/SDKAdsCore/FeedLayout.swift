import Foundation

/// Where ads go in a list of content items (ТЗ 4.1, feed placements): the first ad after `first`
/// items, then one ad after every `step` items. With first 3 and step 8 the rows are
/// c0 c1 c2 AD c3…c10 AD c11…c18 AD …
///
/// Ads go only between content items: an ad whose place is right after the last item is left out,
/// so a list never ends with an ad and an empty list has none. A layout with `first` or `step`
/// below 1 has no ads at all, so a bad answer never breaks the list.
public struct FeedLayout: Equatable {
    /// Bounds the server keeps `first` and `step` in.
    public static let range = 1...500

    public let first: Int
    public let step: Int
    /// Server format of the ad cells: Banner, MREC or Native.
    public let format: String

    public init(first: Int, step: Int, format: String = CodePlacement.nativeFormat) {
        self.first = first
        self.step = step
        self.format = format
    }

    /// No ads anywhere: until the server has answered, or when the feed placement is off.
    public static let empty = FeedLayout(first: 0, step: 0)

    public var hasAds: Bool { first >= 1 && step >= 1 }

    /// The 200 answer of GET /api/v1/feed, or nil when it is not a usable layout.
    public static func parse(_ body: Data) -> FeedLayout? {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let first = integer(json["first"]), let step = integer(json["step"]),
              range.contains(first), range.contains(step) else {
            return nil
        }
        let embedded = [CodePlacement.bannerFormat, CodePlacement.mrecFormat, CodePlacement.nativeFormat]
        guard let format = json["format"] as? String, embedded.contains(format) else { return nil }
        return FeedLayout(first: first, step: step, format: format)
    }

    /// Ads among `contentCount` items.
    public func adCount(contentCount: Int) -> Int {
        guard hasAds, contentCount > first else { return 0 }
        return (contentCount - 1 - first) / step + 1
    }

    /// Rows of the list: the items and the ads between them.
    public func numberOfRows(contentCount: Int) -> Int {
        let items = max(0, contentCount)
        return items + adCount(contentCount: items)
    }

    public func isAd(row: Int) -> Bool {
        adOrdinal(row: row) != nil
    }

    /// 0 for the first ad of the list, 1 for the second, …; nil for a content row.
    public func adOrdinal(row: Int) -> Int? {
        guard hasAds, row >= first else { return nil }
        let offset = row - first
        return offset % (step + 1) == 0 ? offset / (step + 1) : nil
    }

    /// The row of the ad with `ordinal`, nil for a negative ordinal or a layout without ads.
    public func row(adOrdinal ordinal: Int) -> Int? {
        guard hasAds, ordinal >= 0 else { return nil }
        return first + ordinal * (step + 1)
    }

    /// The item shown in `row`, nil for an ad row or a negative row.
    public func contentIndex(row: Int) -> Int? {
        guard row >= 0 else { return nil }
        guard hasAds, row >= first else { return row }
        let offset = row - first
        let block = offset / (step + 1)
        let inBlock = offset % (step + 1)
        guard inBlock > 0 else { return nil }
        return first + block * step + inBlock - 1
    }

    /// The row of item `contentIndex`, for example to reload or scroll to it; nil for a negative index.
    public func row(contentIndex: Int) -> Int? {
        guard contentIndex >= 0 else { return nil }
        guard hasAds, contentIndex >= first else { return contentIndex }
        return contentIndex + (contentIndex - first) / step + 1
    }

    private static func integer(_ value: Any?) -> Int? {
        // JSON booleans are NSNumbers too: true must not read as 1.
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.rounded() == double, abs(double) < 1e9 else { return nil }
        return Int(double)
    }
}
