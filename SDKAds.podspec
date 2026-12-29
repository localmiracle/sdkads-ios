Pod::Spec.new do |s|
  s.name = 'SDKAds'
  s.version = '0.10.1'
  s.summary = 'SDK Ads: banners, interstitials and rewarded ads next to Appodeal.'
  s.homepage = 'https://sdkads.online/ios'
  s.license = { :type => 'Commercial', :text => 'See https://sdkads.online/terms' }
  s.author = { 'SDK Ads' => 'https://sdkads.online' }
  s.source = { :http => 'https://sdkads.online/sdk/ios/SDKAds-0.10.1.zip', :sha256 => '8db6de41f5a4af1ad7e77b4737e3402f843921194886620b54c1ab7484cb073e' }
  s.ios.deployment_target = '15.0'
  s.swift_versions = ['5.9']
  s.module_name = 'SDKAds'
  s.source_files = 'Sources/SDKAdsCore/**/*.swift', 'Sources/SDKAds/**/*.swift'
  s.frameworks = 'UIKit', 'WebKit', 'SwiftUI', 'CryptoKit', 'AdSupport', 'AppTrackingTransparency', 'Network', 'AVFAudio', 'AVFoundation', 'AVKit'
  s.resource_bundles = { 'SDKAdsPrivacy' => ['Sources/SDKAds/PrivacyInfo.xcprivacy'] }
end
