Pod::Spec.new do |s|
  s.name             = 'aether_ios_tab_bar'
  s.version          = '0.1.0'
  s.summary          = 'Native iOS tab bar for the Aether Flutter shell.'
  s.homepage         = 'https://github.com/AetherKiri/Aether'
  s.license          = { :type => 'GPL-3.0' }
  s.author           = 'Aether contributors'
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform         = :ios, '13.0'
  s.swift_version    = '5.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
