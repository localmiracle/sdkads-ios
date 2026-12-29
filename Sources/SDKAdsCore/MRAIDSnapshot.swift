import CoreGraphics
import Foundation

/// One full-screen container sample. Positions are relative to the app window, exposure to
/// the WebView itself (MRAID 3.0 §§6.5, 6.9, 7.5). No app or user identifiers cross the bridge.
public struct MRAIDSnapshot: Equatable {
    private let frame: CGRect
    private let maximum: CGSize
    private let screen: CGSize
    private let landscape: Bool
    private let exposed: CGRect?
    private let volume: Double?

    public init(frame: CGRect, window: CGRect, screen: CGSize, landscape: Bool,
                clips: [CGRect], visible: Bool, outputVolume: Float?) {
        self.frame = frame.offsetBy(dx: -window.minX, dy: -window.minY)
        maximum = window.size
        self.screen = screen
        self.landscape = landscape
        let area = clips.reduce(frame.intersection(window)) { $0.intersection($1) }
        if visible, !area.isNull, !area.isEmpty {
            exposed = area.offsetBy(dx: -frame.minX, dy: -frame.minY)
            volume = outputVolume.flatMap { (0...1).contains($0) ? Double($0) * 100 : nil }
        } else {
            exposed = nil
            volume = nil
        }
    }

    public var visible: Bool { exposed != nil }

    public func message(sdkVersion: String, closed: Bool = false, playVideo: Bool = true) -> [String: Any] {
        var result: [String: Any] = [
            "sdkVersion": sdkVersion, "unload": true, "playVideo": playVideo, "closed": closed,
            "visible": visible && !closed, "visibleRect": NSNull(), "volume": NSNull(),
        ]
        if !frame.isEmpty, maximum.width > 0, maximum.height > 0 {
            result["x"] = frame.minX
            result["y"] = frame.minY
            result["width"] = frame.width
            result["height"] = frame.height
            result["maxWidth"] = maximum.width
            result["maxHeight"] = maximum.height
            result["screenWidth"] = screen.width
            result["screenHeight"] = screen.height
            result["orientation"] = landscape ? "landscape" : "portrait"
            // The app controls rotation. The ad cannot force it.
            result["locked"] = true
        }
        if let exposed, !closed {
            result["visibleRect"] = [
                "x": exposed.minX, "y": exposed.minY, "width": exposed.width, "height": exposed.height,
            ]
            if let volume { result["volume"] = volume }
        }
        return result
    }
}

/// Check the exact input before Foundation can decode escapes or normalise path components.
public struct MRAIDVideoPolicy {
    private let folder: String
    private var touched: Int64?

    public init?(gameURL: String, allowedHost: String) {
        guard gameURL.utf8.count <= 2048,
              let entry = URL(string: gameURL), let host = entry.host,
              host.lowercased() == allowedHost.lowercased(), !host.isEmpty,
              entry.port == nil || entry.port == 443,
              entry.user == nil, entry.password == nil, entry.query == nil, entry.fragment == nil else { return nil }
        let root = "https://" + host + (entry.port == 443 ? ":443" : "") + "/api/v1/playable/games/"
        let index = "/index.html"
        guard gameURL.hasPrefix(root), gameURL.hasSuffix(index),
              gameURL.count > root.count + index.count else { return nil }
        let gameID = gameURL.dropFirst(root.count).dropLast(index.count)
        guard gameID.utf8.allSatisfy(Self.identifier) else { return nil }
        folder = root + gameID + "/"
    }

    /// The timestamp comes from native touch handling only. Clear it when the game loses focus.
    public mutating func touch(_ time: Int64?) { touched = time }

    public mutating func take(_ raw: String, now: Int64) -> URL? {
        defer { touched = nil }
        guard let touched, touched >= 0, now >= touched, now - touched <= 2_000 else { return nil }
        return asset(raw)
    }

    func asset(_ raw: String) -> URL? {
        guard raw.utf8.count <= 2048, raw.hasPrefix(folder), raw.lowercased().hasSuffix(".mp4") else { return nil }
        let path = raw.dropFirst(folder.count)
        guard path.utf8.count <= 200, !path.contains(".."),
              path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ part in
                  guard let first = part.utf8.first, Self.identifier(first) else { return false }
                  return part.utf8.allSatisfy { Self.identifier($0) || $0 == 46 }
              }) else { return nil }
        return URL(string: raw)
    }

    private static func identifier(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 95
    }
}
