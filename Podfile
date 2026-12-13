platform :ios, '26.0'

use_frameworks! :linkage => :static

target 'LaneView' do
  pod 'onnxruntime-c', :path => 'Vendor/onnxruntime-c'
  pod 'MobileVLCKit', '3.6.0'
end

post_install do |installer|
  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '26.0'
    end
  end
end
