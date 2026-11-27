APP := build/Build/Products/Release/Pane.app
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Where `make install` puts the `pane` command.
BINDIR ?= /opt/homebrew/bin

.PHONY: project build install default icon open clean

project:
	xcodegen generate

build: project
	xcodebuild -project Pane.xcodeproj -scheme Pane -configuration Release \
		-derivedDataPath build -quiet build

# Installs to /Applications, registers the Quick Look extension and links the `pane` command.
install: build
	rm -rf /Applications/Pane.app
	cp -R $(APP) /Applications/
	$(LSREGISTER) -f /Applications/Pane.app
	# Only the installed copy should be offered for files, not the build product.
	$(LSREGISTER) -u $(APP) >/dev/null 2>&1 || true
	pluginkit -a /Applications/Pane.app/Contents/PlugIns/PaneQuickLook.appex
	pluginkit -e use -i com.janostik.pane.quicklook
	qlmanage -r >/dev/null 2>&1 || true
	mkdir -p $(BINDIR)
	ln -sf /Applications/Pane.app/Contents/Resources/pane $(BINDIR)/pane
	@echo "Installed /Applications/Pane.app and $(BINDIR)/pane"

# Makes the installed Pane the default app for Markdown, JSON and JSON Lines files.
default:
	swift scripts/set-default.swift

# Re-renders the app icon from scripts/icon.json.
icon:
	swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset scripts/icon.json

open: project
	open Pane.xcodeproj

clean:
	rm -rf build Pane.xcodeproj
