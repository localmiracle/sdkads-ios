// swift-tools-version:5.9
import PackageDescription

// A package of its own: an app without AdMob does not download Google's SDK.
let package = Package(
    name: "SDKAdsAdMob",
    platforms: [
        .iOS(.v15),
    ],
    products: [
        .library(name: "SDKAdsAdMob", targets: ["SDKAdsAdMob"]),
    ],
    dependencies: [
        .package(name: "SDKAds", path: ".."),
        // The version Appodeal 4.4's own AdMob adapter is built for.
        .package(url: "https://github.com/googleads/swift-package-manager-google-mobile-ads.git", from: "13.5.0"),
    ],
    targets: [
        .target(name: "SDKAdsAdMob", dependencies: [
            .product(name: "SDKAds", package: "SDKAds"),
            .product(name: "GoogleMobileAds", package: "swift-package-manager-google-mobile-ads"),
        ]),
    ]
)
