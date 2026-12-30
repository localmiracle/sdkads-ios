# SDK Ads for iOS

[Installation guide](https://sdkads.online/en/ios)

## 0.11.1

- Show playable ads without rewards through the existing interstitial API.
- Display a countdown before the close button appears when the campaign sets a delay.
- Start a preloaded game and its timer when the ad becomes visible.

## 0.10.1

- Wait for a full-screen interactive ad to load before showing the creative.
- Report visibility, clipping, orientation and available audio levels to games built for MRAID.
- Handle unloading and play MP4 assets from the game ZIP in the native player after a user tap.

## 0.10.0

- Show interactive ads in rewarded placements and listen for game events.
- Use custom events and multiple conditions to decide when a player earns a reward.
- Confirm delivery by reward ID and handle pending rewards after a restart.

## 0.7.0

- Placement rules by country, app version and audience share in offline configuration.
- Automatic fullscreen preloading and a format selected by the placement configuration.
- Initialization timing and additional controls for external mediation.

## 0.6.0

- Network chains with a separate direct AdMob adapter.
- Test mode and in-app diagnostics.
- Batched delivery events and retry support.

## 0.5.0

First iOS release with Swift Package Manager support in the SDK archive, CocoaPods distribution and the same delivery protocol as Android.
