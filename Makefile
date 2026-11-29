#!/usr/bin/env make

# CelyaVox Flutter - Makefile pour iOS
# Commandes: make help

.PHONY: help ios-debug ios-release ios-run ios-install clean ios-logs doctor

# Couleurs
BLUE := \033[0;34m
GREEN := \033[0;32m
YELLOW := \033[1;33m
NC := \033[0m

# --dart-define (SUPPORT_EMAIL, ...) injectés dans tous les builds
DART_DEFINES := --dart-define-from-file=config/app_config.json

help:
	@echo "$(BLUE)CelyaVox Flutter - Commandes iOS$(NC)"
	@echo ""
	@echo "$(GREEN)⭐ RAPIDE - Build & Deploy:$(NC)"
	@echo "  make deploy         - Build release + installation sur iPhone (COMPLET!)"
	@echo ""
	@echo "$(GREEN)Development:$(NC)"
	@echo "  make ios-run        - Build debug et run sur iPhone (flutter run)"
	@echo "  make ios-logs       - Afficher les logs en temps réel"
	@echo ""
	@echo "$(GREEN)Build & Release:$(NC)"
	@echo "  make ios-debug      - Build debug complet"
	@echo "  make ios-release    - Build release (app.app)"
	@echo "  make ios-install    - Build debug et install via ios-deploy"
	@echo ""
	@echo "$(GREEN)Maintenance:$(NC)"
	@echo "  make ios-clean      - Nettoyer build/ios"
	@echo "  make ios-clean-pods - Réinstaller CocoaPods"
	@echo "  make doctor         - Vérifier la configuration"
	@echo ""
	@echo "$(YELLOW)Scripts personnalisés:$(NC)"
	@echo "  ./build_and_deploy.sh        - Build release + deploy (recommandé!)"
	@echo "  ./run_ios.sh                 - Flutter run sur appareil"
	@echo "  ./build_ios_xcodebuild.sh    - xcodebuild direct"
	@echo ""

# Development - Flutter run directement sur l'appareil
ios-run:
	@echo "$(BLUE)Building & running on iOS device...$(NC)"
	flutter run -v $(DART_DEFINES)

# Logs en temps réel
ios-logs:
	@echo "$(BLUE)iOS Logs (Ctrl+C pour arrêter):$(NC)"
	flutter logs

# Build debug complet
ios-debug:
	@echo "$(BLUE)Building iOS debug...$(NC)"
	flutter build ios --debug --simulator=false $(DART_DEFINES)

# Build release sans signature
ios-release:
	@echo "$(BLUE)Building iOS release...$(NC)"
	flutter build ios --release --no-codesign $(DART_DEFINES)
	@echo "$(GREEN)✓ Build complete: build/ios/iphoneos/Runner.app$(NC)"


# Build et install via ios-deploy
ios-install:
	@echo "$(BLUE)Building and installing on connected device...$(NC)"
	@if [ -x "./build_and_install_ios.sh" ]; then \
		./build_and_install_ios.sh; \
	else \
		echo "$(YELLOW)Script not found, using flutter run instead...$(NC)"; \
		flutter run; \
	fi

# Créer IPA depuis Runner.app
ios-ipa:
	@echo "$(BLUE)Creating IPA...$(NC)"
	@if [ -d "build/ios/iphoneos/Runner.app" ]; then \
		cd build/ios/iphoneos && \
		mkdir -p Payload && \
		cp -r Runner.app Payload/ && \
		zip -r -q ../../../app.ipa Payload/ && \
		cd ../../.. && \
		echo "$(GREEN)✓ IPA created: app.ipa$$(ls -lh app.ipa | awk '{print " (" $$5 ")"}'$(NC)"; \
	else \
		echo "$(YELLOW)Runner.app not found. Run 'make ios-release' first.$(NC)"; \
	fi

# Nettoyer
ios-clean:
	@echo "$(YELLOW)Cleaning build/ios...$(NC)"
	rm -rf build/ios
	@echo "$(GREEN)✓ Clean complete$(NC)"

# Réinstaller CocoaPods
ios-clean-pods:
	@echo "$(YELLOW)Cleaning and reinstalling CocoaPods...$(NC)"
	cd ios && \
	rm -rf Pods Podfile.lock && \
	pod install && \
	cd ..
	@echo "$(GREEN)✓ CocoaPods reinstalled$(NC)"

# Vérifier la configuration
doctor:
	@echo "$(BLUE)Checking configuration...$(NC)"
	flutter doctor -v
	@echo ""
	@echo "$(BLUE)iOS-specific checks:$(NC)"
	@echo "  Xcode: $$(xcode-select -p)"
	@echo "  CocoaPods: $$(pod --version)"
	@echo "  ios-deploy: $$(ios-deploy --version 2>/dev/null || echo 'Not installed')"
	@echo "  Connected devices:"
	@xcrun xctrace list devices 2>&1 | grep -i "iPhone" || echo "    (none detected)"

# Pub get + pod install (setup initial)
setup-ios:
	@echo "$(BLUE)Setting up iOS environment...$(NC)"
	flutter pub get
	cd ios && pod install && cd ..
	@echo "$(GREEN)✓ iOS setup complete$(NC)"

# Build Release + Deploy en une commande!
deploy: 
	@echo "$(BLUE)Building and deploying to connected iPhone...$(NC)"
	@if [ -x "./build_and_deploy.sh" ]; then \
		./build_and_deploy.sh; \
	else \
		echo "$(RED)Script not found: build_and_deploy.sh$(NC)"; \
		exit 1; \
	fi

# Alias rapide
quick-deploy: deploy
