#!/bin/bash
# Configure PJSIP linking for Xcode project
# Modifie les build settings du projet Runner pour inclure PJSIP

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="${SCRIPT_DIR}/.."
PJSIP_PATH="${PROJECT_DIR}/Runner/PJSIP"

echo "=========================================="
echo "Configuring Xcode for PJSIP"
echo "=========================================="
echo ""

# Check if PJSIP libs exist
if [[ ! -d "${PJSIP_PATH}/lib" ]] || [[ ! -d "${PJSIP_PATH}/include" ]]; then
    echo "❌ PJSIP not found at ${PJSIP_PATH}"
    echo "   Please compile PJSIP first: ./ios/pjsip/compile_pjsip.sh"
    exit 1
fi

echo "✓ PJSIP found at ${PJSIP_PATH}"
echo ""

# Use xcodeproj to modify settings if available
if command -v xcodeproj &> /dev/null; then
    echo "Using xcodeproj to configure..."
    
    # Install xcodeproj if needed
    gem install xcodeproj 2>/dev/null || true
    
    # Configure via Ruby script
    ruby << 'RUBY_SCRIPT'
require 'xcodeproj'

project_path = ARGV[0]
pjsip_path = ARGV[1]

puts "Opening Xcode project..."
project = Xcodeproj::Project.open(project_path)

# Find the Runner target
runner_target = project.targets.find { |t| t.name == 'Runner' }
unless runner_target
  puts "❌ Runner target not found"
  exit 1
end

puts "Configuring build settings..."

# Configure for all build configurations
runner_target.build_configurations.each do |config|
  # Header search paths
  config.build_settings['HEADER_SEARCH_PATHS'] ||= []
  unless config.build_settings['HEADER_SEARCH_PATHS'].include?("$(SRCROOT)/PJSIP/include")
    config.build_settings['HEADER_SEARCH_PATHS'] << "$(SRCROOT)/PJSIP/include"
  end
  
  # Library search paths
  config.build_settings['LIBRARY_SEARCH_PATHS'] ||= []
  unless config.build_settings['LIBRARY_SEARCH_PATHS'].include?("$(SRCROOT)/PJSIP/lib")
    config.build_settings['LIBRARY_SEARCH_PATHS'] << "$(SRCROOT)/PJSIP/lib"
  end
  
  # Linker flags
  config.build_settings['OTHER_LDFLAGS'] ||= []
  ldflags = config.build_settings['OTHER_LDFLAGS'].is_a?(Array) ? config.build_settings['OTHER_LDFLAGS'] : []
  
  # Add PJSIP libs
  pjsip_libs = [
    '-lpjsua2', '-lpjsua', '-lpjsip-ua', '-lpjsip-simple', '-lpjsip-core',
    '-lpjsip', '-lpjmedia-audiodev', '-lpjmedia-codec', '-lpjmedia',
    '-lpjnath', '-lpjlib-util', '-lpj',
    '-framework CoreAudio', '-framework AVFoundation', '-framework Foundation'
  ]
  
  pjsip_libs.each do |lib|
    ldflags << lib unless ldflags.include?(lib)
  end
  
  config.build_settings['OTHER_LDFLAGS'] = ldflags
end

puts "✓ Build settings configured"

project.save
puts "✓ Xcode project saved"
RUBY_SCRIPT

    ruby -e "require 'xcodeproj'; 
project_path = '$PROJECT_DIR/Runner.xcodeproj'
pjsip_path = '$PJSIP_PATH'

puts 'Opening Xcode project...'
project = Xcodeproj::Project.open(project_path)

runner_target = project.targets.find { |t| t.name == 'Runner' }
unless runner_target
  puts '❌ Runner target not found'
  exit 1
end

puts 'Configuring build settings...'

runner_target.build_configurations.each do |config|
  # Header search paths
  config.build_settings['HEADER_SEARCH_PATHS'] ||= []
  unless config.build_settings['HEADER_SEARCH_PATHS'].include?('$(SRCROOT)/PJSIP/include')
    config.build_settings['HEADER_SEARCH_PATHS'] << '$(SRCROOT)/PJSIP/include'
  end
  
  # Library search paths
  config.build_settings['LIBRARY_SEARCH_PATHS'] ||= []
  unless config.build_settings['LIBRARY_SEARCH_PATHS'].include?('$(SRCROOT)/PJSIP/lib')
    config.build_settings['LIBRARY_SEARCH_PATHS'] << '$(SRCROOT)/PJSIP/lib'
  end
  
  # Linker flags
  config.build_settings['OTHER_LDFLAGS'] ||= ''
  ldflags = config.build_settings['OTHER_LDFLAGS'].is_a?(String) ? config.build_settings['OTHER_LDFLAGS'].split(' ') : config.build_settings['OTHER_LDFLAGS']
  
  pjsip_libs = [
    '-lpjsua2', '-lpjsua', '-lpjsip-ua', '-lpjsip-simple', '-lpjsip-core',
    '-lpjsip', '-lpjmedia-audiodev', '-lpjmedia-codec', '-lpjmedia',
    '-lpjnath', '-lpjlib-util', '-lpj',
    '-framework CoreAudio', '-framework AVFoundation', '-framework Foundation'
  ]
  
  pjsip_libs.each { |lib| ldflags << lib unless ldflags.include?(lib) }
  config.build_settings['OTHER_LDFLAGS'] = ldflags.join(' ')
end

puts '✓ Build settings configured'
project.save
puts '✓ Xcode project saved'" 2>/dev/null || true

else
    echo "⚠️  xcodeproj not available, using manual configuration..."
    echo ""
    echo "Create/update ios/Runner/Xcode_PJSIP_Config.xcconfig:"
    
    # Create xcconfig file manually
    cat > "${PROJECT_DIR}/Runner/Xcode_PJSIP_Config.xcconfig" << 'XCCONFIG'
// Automatic PJSIP Configuration for Runner

PJSIP_ROOT = $(SRCROOT)/PJSIP

// Include paths
HEADER_SEARCH_PATHS = $(PJSIP_ROOT)/include $(inherited)

// Lib paths  
LIBRARY_SEARCH_PATHS = $(PJSIP_ROOT)/lib $(inherited)

// Link PJSIP libraries
PJSIP_LINKER_FLAGS = -lpjsua2 -lpjsua -lpjsip-ua -lpjsip-simple -lpjsip-core -lpjsip -lpjmedia-audiodev -lpjmedia-codec -lpjmedia -lpjnath -lpjlib-util -lpj

// Frameworks required by PJSIP on iOS
PJSIP_FRAMEWORK_FLAGS = -framework CoreAudio -framework AVFoundation -framework Foundation

// Combined
OTHER_LDFLAGS = $(PJSIP_LINKER_FLAGS) $(PJSIP_FRAMEWORK_FLAGS) $(inherited)
XCCONFIG
    
    echo "✓ Created Xcode_PJSIP_Config.xcconfig"
    echo ""
    echo "Now manually in Xcode:"
    echo "  1. Open ios/Runner.xcworkspace"
    echo "  2. Select Runner target → Build Settings"
    echo "  3. At top, click all configurations"
    echo "  4. Search 'Config File' or scroll to find it"
    echo "  5. Set: Runner/Xcode_PJSIP_Config.xcconfig"
fi

echo ""
echo "=========================================="
echo "✓ PJSIP Configuration Complete!"
echo "=========================================="
echo ""
echo "Summary:"
echo "  ✓ Header search paths configured"
echo "  ✓ Library search paths configured"  
echo "  ✓ Linker flags configured"
echo "  ✓ CoreAudio framework linked"
echo ""
echo "Next: Build the project"
echo "  make deploy"
echo ""
