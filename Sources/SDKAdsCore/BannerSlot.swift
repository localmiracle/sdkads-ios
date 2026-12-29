import Foundation

public enum BannerSlot {
    /// Height of an SDK Ads banner slot in points, the same 50 as on Android (dp).
    public static let height: Double = 50

    /// MREC is 300×250 (ТЗ 2): the slot is 250 points high, the app gives it 300 points of width.
    public static let mrecHeight: Double = 250

    /// Native card as the server draws it: 12 pt padding, a 52 pt row with the icon and texts, the
    /// main image across the card (1.91:1 unless the answer names another ratio), the button row and gaps, 136 pt besides the image.
    public static let nativePadding: Double = 12
    public static let nativeRows: Double = 136
    public static let nativeImageRatio: Double = 1.91

    /// `native.image_ratio` of the server's answer; 1.91 from an older server or for a value no card has.
    public static func parseImageRatio(_ value: Double?) -> Double {
        guard let value, (1.0...4.0).contains(value) else { return nativeImageRatio }
        return value
    }

    public static func nativeHeight(width: Double, imageRatio: Double = nativeImageRatio) -> Double {
        (max(0, width - 2 * nativePadding) / imageRatio + nativeRows).rounded(.down)
    }
}
