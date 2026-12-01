PHASE ?= dev
SIM ?= platform=iOS Simulator,name=iPhone 17 Pro Max
export SIM
DEVICE ?= $(shell xcrun devicectl list devices 2>/dev/null | awk '/iPhone/ {print $$3; exit}')

.PHONY: project ipa device test audit
project:
	xcodegen generate

test: project
	xcodebuild test -project Milo.xcodeproj -scheme Milo -skipMacroValidation -skipPackagePluginValidation -derivedDataPath build/dd -destination "$(SIM)" -quiet

ipa:
	scripts/build-ipa.sh $(PHASE)

device: project
	xcodebuild build -project Milo.xcodeproj -scheme Milo -skipMacroValidation -skipPackagePluginValidation -configuration Release -destination "generic/platform=iOS" -allowProvisioningUpdates -derivedDataPath build/dd
	xcrun devicectl device install app --device $(DEVICE) build/dd/Build/Products/Release-iphoneos/Milo.app

audit:
	scripts/network-audit.sh build/$(PHASE)/Payload/Milo.app
