Pod::Spec.new do |s|
  s.name             = 'vlc_flutter'
  s.version          = '0.1.0'
  s.summary          = 'LibVLC 4 playback using native Flutter external textures.'
  s.description      = 'Direct FFI control and IOSurface-backed GPU output for LibVLC 4.'
  s.homepage         = 'https://github.com/arcticfox1919/vlc-flutter'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'arcticfox' => 'arcticfox1919@users.noreply.github.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*.{h,m,mm}'
  s.public_header_files = 'Classes/VlcFlutterPlugin.h'
  s.dependency 'Flutter'
  s.dependency 'VLCKit', '4.0.0a26'
  s.platform = :ios, '15.0'
  s.requires_arc = true
  s.frameworks = 'CoreImage', 'CoreVideo', 'OpenGLES', 'IOSurface', 'Metal', 'QuartzCore'
  s.pod_target_xcconfig = {
    'HEADER_SEARCH_PATHS' => '$(inherited) "$(PODS_XCFRAMEWORKS_BUILD_DIR)/VLCKit/VLCKit.framework/Headers"',
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'GCC_ENABLE_CPP_EXCEPTIONS' => 'YES',
    'GCC_SYMBOLS_PRIVATE_EXTERN' => 'NO'
  }
end
