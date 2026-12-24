Pod::Spec.new do |s|
  s.name = 'SDKAds'
  s.version = '0.7.0'
  s.summary = 'SDK Ads: banners, interstitials and rewarded ads next to Appodeal.'
  s.homepage = 'https://sdkads.online/ios'
  s.license = { :type => 'Commercial', :text => 'See https://sdkads.online/terms' }
  s.author = { 'SDK Ads' => 'https://sdkads.online' }
  s.source = { :http => 'https://sdkads.online/sdk/ios/SDKAds-0.7.0.zip', :sha256 => 'd6a7f11c2cc4150f626452a3c8f23e75a235a4f2c66297fdeab1ac6c78519a94' }
  s.ios.deployment_target = '15.0'
  s.swift_versions = ['5.9']
  s.module_name = 'SDKAds'
  s.source_files = 'Sources/SDKAdsCore/**/*.swift', 'Sources/SDKAds/**/*.swift'
  s.frameworks = 'UIKit', 'WebKit', 'SwiftUI', 'CryptoKit', 'AdSupport', 'AppTrackingTransparency', 'Network'
  s.resource_bundles = { 'SDKAdsPrivacy' => ['Sources/SDKAds/PrivacyInfo.xcprivacy'] }
end
