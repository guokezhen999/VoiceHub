Pod::Spec.new do |spec|
  spec.name = 'voice_duplex_audio'
  spec.version = '0.0.1'
  spec.summary = 'Native duplex audio for VoiceHub translation.'
  spec.homepage = 'https://localhost/voice_duplex_audio'
  spec.license = { :type => 'Proprietary' }
  spec.author = 'VoiceHub'
  spec.source = { :path => '.' }
  spec.source_files = 'Classes/**/*'
  spec.ios.deployment_target = '14.0'
  spec.osx.deployment_target = '10.15'
  spec.ios.dependency 'Flutter'
  spec.osx.dependency 'FlutterMacOS'
  spec.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  spec.swift_version = '5.0'
end
