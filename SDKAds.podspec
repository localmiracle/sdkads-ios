Pod::Spec.new do |s|
  s.name = 'SDKAds'
  s.version = '0.10.0'
  s.summary = 'SDK Ads: banners, interstitials and rewarded ads next to Appodeal.'
  s.homepage = 'https://sdkads.online/ios'
  s.license = { :type => 'Commercial', :text => 'See https://sdkads.online/terms' }
  s.author = { 'SDK Ads' => 'https://sdkads.online' }
  s.source = { :http => 'https://sdkads.online/sdk/ios/SDKAds-0.10.0.zip', :sha256 => 'd11ff0cc88425f35e61365fc836492e58cc2f2ee8fb6cfa7da8ac527a1919ac8' }
  s.ios.deployment_target = '15.0'
  s.swift_versions = ['5.9']
  s.module_name = 'SDKAds'
  s.source_files = 'Sources/SDKAdsCore/**/*.swift', 'Sources/SDKAds/**/*.swift'
  s.frameworks = 'UIKit', 'WebKit', 'SwiftUI', 'CryptoKit', 'AdSupport', 'AppTrackingTransparency', 'Network'
  s.resource_bundles = { 'SDKAdsPrivacy' => ['Sources/SDKAds/PrivacyInfo.xcprivacy'] }
end
