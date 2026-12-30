Pod::Spec.new do |s|
  s.name = 'SDKAdsAdMob'
  s.version = '0.11.1'
  s.summary = 'AdMob adapter for SDK Ads.'
  s.homepage = 'https://sdkads.online/ios'
  s.license = { :type => 'Commercial', :text => 'See https://sdkads.online/terms' }
  s.author = { 'SDK Ads' => 'https://sdkads.online' }
  s.source = { :http => 'https://sdkads.online/sdk/ios/SDKAds-0.11.1.zip', :sha256 => '588faa6e8fabaee2fed763220cc15224ae3ed73a07c90da2227156785b8877b1' }
  s.ios.deployment_target = '15.0'
  s.swift_versions = ['5.9']
  s.module_name = 'SDKAdsAdMob'
  s.source_files = 'AdMob/Sources/SDKAdsAdMob/**/*.swift'
  s.static_framework = true
  s.dependency 'SDKAds', '0.11.1'
  s.dependency 'Google-Mobile-Ads-SDK', '~> 13.5'
end
