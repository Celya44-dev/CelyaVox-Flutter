Pod::Spec.new do |s|
  s.name             = 'provisioning_plugin'
  s.version          = '1.0.0'
  s.summary          = 'Provisioning plugin for iOS'
  s.description      = 'A local Flutter provisioning plugin for iOS.'
  s.homepage         = 'https://celya.fr'
  s.license          = { :type => 'MIT', :text => 'MIT' }
  s.author           = { 'Celya' => 'info@celya.fr' }
  s.source           = { :path => '.' }
  s.source_files = 'Classes/**/*'
  s.platform = :ios, '11.0'
  s.dependency 'Flutter'
  s.static_framework = true
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.0'
end
