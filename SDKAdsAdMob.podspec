Pod::Spec.new do |s|
  s.name = 'SDKAdsAdMob'
  s.version = '0.10.1'
  s.summary = 'AdMob adapter for SDK Ads.'
  s.homepage = 'https://sdkads.online/ios'
  s.license = { :type => 'Commercial', :text => 'See https://sdkads.online/terms' }
  s.author = { 'SDK Ads' => 'https://sdkads.online' }
  s.source = { :http => 'https://sdkads.online/sdk/ios/SDKAds-0.10.1.zip', :sha256 => '8db6de41f5a4af1ad7e77b4737e3402f843921194886620b54c1ab7484cb073e' }
  s.ios.deployment_target = '15.0'
  s.swift_versions = ['5.9']
  s.module_name = 'SDKAdsAdMob'
  s.source_files = 'AdMob/Sources/SDKAdsAdMob/**/*.swift'
  s.static_framework = true
  s.dependency 'SDKAds', '0.10.1'
  s.dependency 'Google-Mobile-Ads-SDK', '~> 13.5'
end
