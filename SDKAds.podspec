Pod::Spec.new do |s|
  s.name = 'SDKAds'
  s.version = '0.11.1'
  s.summary = 'SDK Ads: banners, interstitials and rewarded ads next to Appodeal.'
  s.homepage = 'https://sdkads.online/ios'
  s.license = { :type => 'Commercial', :text => 'See https://sdkads.online/terms' }
  s.author = { 'SDK Ads' => 'https://sdkads.online' }
  s.source = { :http => 'https://sdkads.online/sdk/ios/SDKAds-0.11.1.zip', :sha256 => '588faa6e8fabaee2fed763220cc15224ae3ed73a07c90da2227156785b8877b1' }
  s.ios.deployment_target = '15.0'
  s.swift_versions = ['5.9']
  s.module_name = 'SDKAds'
  s.source_files = 'Sources/SDKAdsCore/**/*.swift', 'Sources/SDKAds/**/*.swift'
  s.frameworks = 'UIKit', 'WebKit', 'SwiftUI', 'CryptoKit', 'AdSupport', 'AppTrackingTransparency', 'Network', 'AVFAudio', 'AVFoundation', 'AVKit'
  s.resource_bundles = { 'SDKAdsPrivacy' => ['Sources/SDKAds/PrivacyInfo.xcprivacy'] }
end
