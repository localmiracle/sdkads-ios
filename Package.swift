// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SDKAds",
    platforms: [
        // iOS 15 is the minimum of Appodeal 4.4, which SDK Ads works next to.
        .iOS(.v15),
    ],
    products: [
        .library(name: "SDKAds", targets: ["SDKAds"]),
    ],
    targets: [
        // Platform-independent logic: signed bootstrap, server decisions, reports, events. Foundation, CryptoKit and CoreGraphics only.
        .target(name: "SDKAdsCore"),
        // UIKit, WebKit and SwiftUI: banner view, feed, SwiftUI slot, fullscreen ads, Appodeal runtime check.
        // PrivacyInfo.xcprivacy: the data the SDK collects, for the app's Privacy Manifest (ТЗ 10.3).
        .target(name: "SDKAds", dependencies: ["SDKAdsCore"], resources: [.copy("PrivacyInfo.xcprivacy")]),
        .testTarget(name: "SDKAdsCoreTests", dependencies: ["SDKAdsCore"], resources: [.copy("playable-cases.json")]),
    ]
)
