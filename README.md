# SDK Ads for iOS

Run your own banner, interstitial and rewarded campaigns in iOS apps. Set up placements in the [SDK Ads dashboard](https://sdkads.online/login), then adjust ad delivery and frequency without shipping an app update.

**0.11.1** · iOS 15+ · Swift 5.9 · [Release notes](CHANGELOG.md) · [Инструкция на русском](https://sdkads.online/ios)

## Swift Package Manager

In Xcode, use **File → Add Package Dependencies**, enter `https://github.com/localmiracle/sdkads-ios.git`, select exact version `0.11.1` and add the `SDKAds` product. In a package manifest use

```swift
.package(url: "https://github.com/localmiracle/sdkads-ios.git", exact: "0.11.1")
```

## CocoaPods

Alternatively, add the following line to your target and run `pod install`. The versioned podspec pins this release. Commit your Podfile.lock.

```ruby
pod 'SDKAds', :podspec => 'https://sdkads.online/sdk/ios/0.11.1/SDKAds.podspec'
```

## Try the example

1. Register the exact Bundle ID of your test app in SDK Ads. Upload the signed config to the app's HTTPS site, verify it in the dashboard and create placements and an active test campaign for each format.
2. Open **Connect** (Подключить) and use the generated `SDKAds.initialize(config:)` call at launch. Set `testMode: true` in the test configuration. Keep live values out of version control.
3. Add [AdsViewController.swift](Example/AdsViewController.swift) to your app target and present `AdsViewController()` in a debug build. It attaches a banner, handles fullscreen results and lets you open diagnostics.

[Privacy manifest](Sources/SDKAds/PrivacyInfo.xcprivacy) · [Optional AdMob adapter](AdMob) · [Package manifest](Package.swift)

## Interactive rewards

Register `SDKAds.setInteractiveListener` at each launch. In `onUserEarnedReward`, use `reward.id` to grant the reward once and persist the result. Call `SDKAds.confirmReward(reward.id)` after saving it. The SDK can retry delivery after a restart. For rewarded games, use this callback as the only source of rewards. The close result can indicate the same reward.

## Full-screen games

Your existing `SDKAds.showInterstitial` call can display a game without a reward. In the example, use the **Interstitial** button with a placement that has an active game campaign. If the campaign sets a delay, a countdown shows when the close button will appear. Interstitial games require no reward listener.

A preloaded game starts when its ad screen becomes visible. The SDK reports the visible area and available audio level to games built for MRAID. The host app controls orientation. The SDK can play an MP4 from the same game ZIP after a tap. External video URLs and redirects are blocked. Check the [interactive ad guide](https://sdkads.online/en/docs#games) and test each creative on your target devices.

## Check delivery

On the first launch, allow time for the signed config to load. Check the app identifier, verification status, placement format and active campaigns if a slot is empty. A no-fill result should let the user continue. Grant a reward only after a successful rewarded completion. Test mode in SDK Ads does not enable test ads in other networks.

The example uses SDK Ads alone. If you also use Appodeal, initialize it separately, handle a network result in your app and report a network impression only after it happens. Review each provider’s consent settings before requesting ads.

[iOS guide](https://sdkads.online/en/ios) · [App Store privacy details](https://sdkads.online/en/app-privacy) · [Privacy](https://sdkads.online/en/privacy) · [Terms](https://sdkads.online/en/terms)

For integration questions, open an issue with your SDK version, OS version and minimal reproduction. Omit tokens, app keys, device identifiers, configs, full URLs and personal data. See the [commercial notice](LICENSE.md).
