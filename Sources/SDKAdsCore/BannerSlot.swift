import Foundation

public enum BannerSlot {
    /// Height of an SDK Ads banner slot in points, the same 50 as on Android (dp).
    public static let height: Double = 50

    /// MREC is 300×250 (ТЗ 2): the slot is 250 points high, the app gives it 300 points of width.
    public static let mrecHeight: Double = 250

    /// Native card as the server draws it: 12 pt padding, a 52 pt row with the icon and texts, the
    /// main image 1.91:1 across the card, the button row and gaps, 136 pt besides the image.
    public static let nativePadding: Double = 12
    public static let nativeRows: Double = 136
    public static let nativeImageRatio: Double = 1.91

    public static func nativeHeight(width: Double) -> Double {
        (max(0, width - 2 * nativePadding) / nativeImageRatio + nativeRows).rounded(.down)
    }
}
