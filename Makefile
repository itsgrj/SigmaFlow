EXEC     := SigmaFlow
MCPEXEC  := SigmaFlowMCP
HOSTEXEC := SigmaFlowBrowserHost
CONFIG   := debug

## Build products live OUTSIDE this directory, for the same reason the .app does.
##
## ~/Desktop is iCloud/file-provider synced, and the provider mutates files inside
## .build while the compiler is using them — producing "input file was modified during
## the build" on random object files, and occasionally a wedged swift-frontend stuck at
## 0% CPU. Moving the scratch path to ~/Library/Caches (never synced) removes the race.
SCRATCH  := $(HOME)/Library/Caches/SigmaFlowBuild/scratch
BUILD    := $(SCRATCH)/$(CONFIG)/$(EXEC)
MCPBUILD := $(SCRATCH)/$(CONFIG)/$(MCPEXEC)
HOSTBUILD := $(SCRATCH)/$(CONFIG)/$(HOSTEXEC)
## The MediaRemote bridge /usr/bin/perl loads for "pause media while recording".
MEDIAHOST  := libSigmaFlowMediaHost.dylib
MEDIABUILD := $(SCRATCH)/$(CONFIG)/$(MEDIAHOST)

## The bundle is assembled and signed OUTSIDE this directory on purpose.
##
## This tree lives under ~/Desktop, which is iCloud/file-provider synced. The provider
## stamps com.apple.FinderInfo onto files inside an .app faster than we can strip them,
## and codesign hard-refuses anything carrying them ("resource fork, Finder information,
## or similar detritus not allowed"). `xattr -cr` immediately before signing is not enough
## — the provider re-stamps in between. Staging in ~/Library/Caches sidesteps it entirely.
STAGE    := $(HOME)/Library/Caches/SigmaFlowBuild
APPNAME  := SigmaFlow.app
BUNDLE   := $(STAGE)/$(APPNAME)
CONTENTS := $(BUNDLE)/Contents

## TCC and the keychain both key their grants to the code signature, so an ad-hoc
## signature — which changes on every build — makes the user re-grant Accessibility and
## re-approve keychain reads after every `make`. Any *stable* identity fixes that: a
## Developer ID if one is present, otherwise the self-signed "SigmaFlow Dev" code-signing
## certificate in the login keychain (create it once via Keychain Access ▸ Certificate
## Assistant, type Code Signing). Falls back to ad-hoc ("-") on a machine with neither.
SIGN_ID := $(shell security find-identity -v -p codesigning 2>/dev/null \
             | grep -E "Developer ID Application|SigmaFlow Dev" | head -1 | sed -E 's/.*"(.*)".*/\1/')
ifeq ($(strip $(SIGN_ID)),)
SIGN_ID := -
endif

.PHONY: all build app run install clean dmg release sparkle-tools extension-zip site site-preview ios ios-run

all: app

## C and C++ are optimised even in the debug build: MLX (picture descriptions) is C++, and
## at -O0 it is several times slower; Swift stays unoptimised and quick to build.
##
## The native build system on purpose. Swift 6.4 (Xcode 27) builds with Swift Build by
## default, which compiles MLX's .metal kernels and fails without Xcode's separate Metal
## Toolchain; the app never uses those, it loads the prebuilt mlx.metallib instead.
build:
	swift build -c $(CONFIG) --build-system native -Xcc -O2 -Xcxx -O2 --scratch-path "$(SCRATCH)"

## Assemble a real .app bundle. TCC (microphone + Accessibility) keys on bundle identity
## and code signature, so the raw SwiftPM binary can't be used directly.
app: build
	@rm -rf "$(BUNDLE)"
	@mkdir -p "$(CONTENTS)/MacOS" "$(CONTENTS)/Resources"
	@cp $(BUILD) "$(CONTENTS)/MacOS/$(EXEC)"
	@# The MCP helper Claude Desktop launches. In MacOS/ so codesign covers it as
	@# nested code rather than treating it as a stray resource.
	@if [ -f $(MCPBUILD) ]; then cp $(MCPBUILD) "$(CONTENTS)/MacOS/sigmaflow-mcp"; fi
	@# The helper a browser starts for SigmaFlow's extension (Sources/SigmaFlowBrowserHost),
	@# named in the manifest Support/BrowserBridge.swift writes into each browser.
	@if [ -f $(HOSTBUILD) ]; then cp $(HOSTBUILD) "$(CONTENTS)/MacOS/sigmaflow-browser"; fi
	@# The MediaRemote bridge, loaded by /usr/bin/perl rather than by the app — see
	@# Sources/SigmaFlowMediaHost/MediaHost.c. Missing file = pause-media silently off.
	@if [ -f $(MEDIABUILD) ]; then \
		mkdir -p "$(CONTENTS)/Frameworks"; cp $(MEDIABUILD) "$(CONTENTS)/Frameworks/$(MEDIAHOST)"; \
	fi
	@# Sparkle, for updates (Sources/SigmaFlow/Support/Updates.swift). ditto keeps the
	@# framework's symlinks. Its XPC services exist for sandboxed apps; SigmaFlow is not one.
	@mkdir -p "$(CONTENTS)/Frameworks"
	@ditto "$(SCRATCH)/$(CONFIG)/Sparkle.framework" "$(CONTENTS)/Frameworks/Sparkle.framework"
	@rm -rf "$(CONTENTS)/Frameworks/Sparkle.framework/XPCServices" \
		"$(CONTENTS)/Frameworks/Sparkle.framework/Versions/B/XPCServices"
	@cp Resources/Info.plist "$(CONTENTS)/Info.plist"
	@if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns "$(CONTENTS)/Resources/"; fi
	@# Geist Pixel, Geist Mono and Geist (OFL) — registered via ATSApplicationFontsPath in Info.plist.
	@if [ -d Resources/Fonts ]; then cp -R Resources/Fonts "$(CONTENTS)/Resources/Fonts"; fi
	@# The window background: the Death of Socrates in colour (public domain, Wikimedia Commons).
	@if [ -f Resources/background-colour.jpg ]; then cp Resources/background-colour.jpg "$(CONTENTS)/Resources/"; fi
	@# IBM Carbon icons (Apache 2.0), loaded by name as template images.
	@if [ -d Resources/Icons ]; then cp -R Resources/Icons "$(CONTENTS)/Resources/Icons"; fi
	@# First-party provider marks shown in the Styles engine picker.
	@if [ -d Resources/ProviderMarks ]; then cp -R Resources/ProviderMarks "$(CONTENTS)/Resources/ProviderMarks"; fi
	@# The screenshot in Claude Desktop's Install box for SigmaFlow (Sources/SigmaFlow/Support/
	@# ClaudeConnection.swift): Figma 3.24, a made-up meeting, never a real recording.
	@if [ -d Resources/ClaudeExtension ]; then cp -R Resources/ClaudeExtension "$(CONTENTS)/Resources/ClaudeExtension"; fi
	@# Covers for the bookshelf on Transcriptions > Insights, one Open Library cover per book
	@# (Sources/SigmaFlow/Support/UsageInsights.swift). They belong to their publishers.
	@if [ -d Resources/BookCovers ]; then cp -R Resources/BookCovers "$(CONTENTS)/Resources/BookCovers"; fi
	@# The language check for Tamil meetings: SpeechBrain VoxLingua107 ECAPA (Apache 2.0) as
	@# CoreML, compiled by the app on first use (Sources/SigmaFlow/Meetings/LanguageCheck.swift).
	@if [ -d Resources/LanguageCheck ]; then cp -R Resources/LanguageCheck "$(CONTENTS)/Resources/LanguageCheck"; fi
	@# TinyASR's list of language packs, pinned and hashed (Vendor/TinyASR/README.md): the app
	@# downloads a pack from it the first time its language is needed (Transcription/TinyASRPacks.swift).
	@mkdir -p "$(CONTENTS)/Resources/TinyASR" && cp Vendor/TinyASR/models.json "$(CONTENTS)/Resources/TinyASR/models.json"
	@# The browser extension (BrowserExtension/), copied out by Settings, Connections, Add, for
	@# the browser to load until it is on the Chrome Web Store.
	@if [ -d BrowserExtension ]; then cp -R BrowserExtension "$(CONTENTS)/Resources/BrowserExtension"; fi
	@# The silver update badge's liquid metal (Shaders/LiquidMetal.metal, UI/SilverBadge.swift),
	@# compiled here because SwiftPM's native build cannot compile Metal. Only the Mac that
	@# builds needs Xcode's Metal Toolchain (xcodebuild -downloadComponent MetalToolchain); the
	@# compiled file ships inside the app. Without the toolchain the badge is a still white pill.
	@mkdir -p "$(SCRATCH)/shaders"
	@if xcrun -sdk macosx metal -std=metal3.1 -mmacosx-version-min=26.0 -Wno-unused-function \
			-c Shaders/LiquidMetal.metal -o "$(SCRATCH)/shaders/LiquidMetal.air" 2>/dev/null \
		&& xcrun -sdk macosx metallib "$(SCRATCH)/shaders/LiquidMetal.air" \
			-o "$(CONTENTS)/Resources/LiquidMetal.metallib"; then :; \
	else echo "warning: no Metal Toolchain, so the update badge's metal stays still (xcodebuild -downloadComponent MetalToolchain)"; fi
	@printf 'APPL????' > "$(CONTENTS)/PkgInfo"
	@# Belt and braces: the staging dir isn't synced, but the copied binary can still carry
	@# xattrs inherited from the synced .build directory.
	@xattr -cr "$(BUNDLE)"
	@# Nested executables must be signed BEFORE the bundle that contains them. Signing
	@# only the outer bundle leaves sigmaflow-mcp as an unsigned Mach-O inside a sealed
	@# bundle, which invalidates the app's signature — and an app with a broken signature
	@# is refused Accessibility by TCC, so every hotkey silently dies.
	@if [ -f "$(CONTENTS)/MacOS/sigmaflow-mcp" ]; then \
		codesign --force --sign "$(SIGN_ID)" --options runtime --timestamp=none \
			"$(CONTENTS)/MacOS/sigmaflow-mcp"; \
	fi
	@if [ -f "$(CONTENTS)/MacOS/sigmaflow-browser" ]; then \
		codesign --force --sign "$(SIGN_ID)" --options runtime --timestamp=none \
			"$(CONTENTS)/MacOS/sigmaflow-browser"; \
	fi
	@if [ -f "$(CONTENTS)/Frameworks/$(MEDIAHOST)" ]; then \
		codesign --force --sign "$(SIGN_ID)" --timestamp=none \
			"$(CONTENTS)/Frameworks/$(MEDIAHOST)"; \
	fi
	@# Sparkle's helpers first, then the framework around them. Every release must be signed
	@# with the same identity as the last, or the updated app loses Accessibility.
	@codesign --force --sign "$(SIGN_ID)" --options runtime --timestamp=none \
		"$(CONTENTS)/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
	@codesign --force --sign "$(SIGN_ID)" --options runtime --timestamp=none \
		"$(CONTENTS)/Frameworks/Sparkle.framework/Versions/B/Updater.app"
	@codesign --force --sign "$(SIGN_ID)" --options runtime --timestamp=none \
		"$(CONTENTS)/Frameworks/Sparkle.framework"
	@codesign --force --sign "$(SIGN_ID)" \
		--entitlements Resources/$(EXEC).entitlements \
		--options runtime \
		--timestamp=none \
		"$(BUNDLE)"
	@codesign --verify --strict "$(BUNDLE)" && echo "signature verified"
	@echo "built $(BUNDLE)  [signed: $(SIGN_ID)]"

## Only ever targets the SigmaFlow executable — never the separate `sigmaflow` app.
run: app
	@pkill -x $(EXEC) 2>/dev/null || true
	@open "$(BUNDLE)"

## Ad-hoc signatures change on every rebuild, which resets the Accessibility grant.
## Installing to /Applications keeps the path stable and makes re-granting a one-click fix.
install: app
	@pkill -x $(EXEC) 2>/dev/null || true
	@# $(BUNDLE) is an absolute staging path — the destination must use $(APPNAME) alone.
	@rm -rf "/Applications/$(APPNAME)"
	@cp -R "$(BUNDLE)" "/Applications/$(APPNAME)"
	@# Launch Services and the Services menu read the new Info.plist: audio and video open
	@# with SigmaFlow, and Finder's right-click offers Transcribe with SigmaFlow.
	@/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/$(APPNAME)"
	@/System/Library/CoreServices/pbs -update
	@open "/Applications/$(APPNAME)"
	@echo "installed to /Applications/$(APPNAME)"

## A shareable disk image: Release build, your icon, drag-to-Applications layout.
## Lands as SigmaFlow.dmg next to this Makefile — that's the file you send.
##
## Friends will hit Gatekeeper on first open ("Open Anyway" lives in System Settings ▸
## Privacy & Security) because the app isn't notarized. Expected without a paid
## Developer ID; tell them once and it never asks again.
dmg:
	@$(MAKE) app CONFIG=release
	@rm -rf "$(STAGE)/dmg" "$(EXEC).dmg"
	@mkdir -p "$(STAGE)/dmg"
	@cp -R "$(BUNDLE)" "$(STAGE)/dmg/$(APPNAME)"
	@ln -s /Applications "$(STAGE)/dmg/Applications"
	@hdiutil create -volname "$(EXEC)" -srcfolder "$(STAGE)/dmg" -ov -format UDZO "$(EXEC).dmg" >/dev/null
	@rm -rf "$(STAGE)/dmg"
	@echo "wrote $(EXEC).dmg — that's the file to send"

## Sparkle's command-line tools (generate_keys, sign_update), pinned like the framework.
SPARKLE_VERSION := 2.10.1
SPARKLE_SHA256  := 1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
SPARKLE_HOME    := $(STAGE)/sparkle-$(SPARKLE_VERSION)
SPARKLE_TOOLS   := $(SPARKLE_HOME)/bin

## The browser extension as the Chrome Web Store takes it, outside the repo. The store
## refuses the manifest's `key`, so it is left out. `make extension-zip FIRST=1` is for the
## first upload only: it adds the private key as key.pem, which is how the store keeps the
## ID the app's helper manifest names (gcaepogaaolbllpamlfmbdnliikmmgfj). Never commit it.
EXTKEY := $(HOME)/.config/sigmaflow/browser-extension-key.pem
extension-zip:
	@rm -rf "$(STAGE)/extension" "$(STAGE)/SigmaFlow-extension.zip"
	@mkdir -p "$(STAGE)"
	@cp -R BrowserExtension "$(STAGE)/extension"
	@python3 -I -c 'import json,sys; p=sys.argv[1]; m=json.load(open(p)); m.pop("key",None); json.dump(m,open(p,"w"),indent=2,ensure_ascii=False)' "$(STAGE)/extension/manifest.json"
	@if [ "$(FIRST)" = 1 ]; then cp "$(EXTKEY)" "$(STAGE)/extension/key.pem"; fi
	@find "$(STAGE)/extension" -name .DS_Store -delete
	@cd "$(STAGE)/extension" && zip -qr -X ../SigmaFlow-extension.zip .
	@rm -rf "$(STAGE)/extension"
	@echo "wrote $(STAGE)/SigmaFlow-extension.zip$(if $(filter 1,$(FIRST)), (with key.pem: first upload only),)"

sparkle-tools:
	@if [ ! -x "$(SPARKLE_TOOLS)/sign_update" ]; then \
		mkdir -p "$(SPARKLE_HOME)" && \
		curl -sSLf -o "$(SPARKLE_HOME)/Sparkle.tar.xz" \
			"https://github.com/sparkle-project/Sparkle/releases/download/$(SPARKLE_VERSION)/Sparkle-$(SPARKLE_VERSION).tar.xz" && \
		echo "$(SPARKLE_SHA256)  $(SPARKLE_HOME)/Sparkle.tar.xz" | shasum -a 256 -c - >/dev/null && \
		tar -xf "$(SPARKLE_HOME)/Sparkle.tar.xz" -C "$(SPARKLE_HOME)"; \
	fi

## A release that every copy of SigmaFlow updates to by itself (Support/Updates.swift).
##
##   1. Raise CFBundleShortVersionString and CFBundleVersion in Resources/Info.plist, write
##      docs/releases/<version>.md (the GitHub release's words), commit, push.
##   2. make release
##
## It builds from a clean copy of the pushed commit, never from this folder, so work in
## progress here is never shipped. The DMG is signed with the private key in this Mac's login
## keychain (account sigmaflow; back it up with `generate_keys --account sigmaflow -x FILE`,
## or no copy of SigmaFlow can be updated again), put on GitHub as SigmaFlow.dmg (the README's
## Download button names it), and only then added to appcast.xml, so the list never points
## at a file that isn't there yet.
VERSION  = $(shell /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
RELSRC   := $(STAGE)/release-src
RELNOTES  = docs/releases/$(VERSION).md
REPO     := itsgrj/SigmaFlow

release: sparkle-tools
	@if [ -n "$$(git status --porcelain -- Resources/Info.plist appcast.xml $(RELNOTES))" ]; then \
		echo "Commit Resources/Info.plist, appcast.xml and $(RELNOTES) first."; exit 1; fi
	@if [ ! -f "$(RELNOTES)" ]; then echo "Write $(RELNOTES) first: it is the release's page."; exit 1; fi
	@git fetch -q origin --tags
	@if git rev-parse -q --verify "refs/tags/v$(VERSION)" >/dev/null; then \
		echo "v$(VERSION) is out already: raise both versions in Resources/Info.plist."; exit 1; fi
	@if ! git merge-base --is-ancestor HEAD origin/main; then \
		echo "Push first: a release is built from what is on GitHub."; exit 1; fi
	@git worktree remove --force "$(RELSRC)" 2>/dev/null; git worktree prune
	@git worktree add -q --detach "$(RELSRC)" HEAD
	@$(MAKE) -C "$(RELSRC)" dmg SCRATCH="$(STAGE)/release-scratch"
	@keys=$$(mktemp -d); \
		"$(SPARKLE_TOOLS)/generate_keys" --account sigmaflow -x "$$keys/key" >/dev/null && \
		"$(SPARKLE_TOOLS)/sign_update" --ed-key-file "$$keys/key" "$(RELSRC)/$(EXEC).dmg" > "$$keys/signature"; \
		status=$$?; signature=$$(cat "$$keys/signature" 2>/dev/null); \
		rm -f "$$keys/key" "$$keys/signature"; rmdir "$$keys"; \
		[ $$status -eq 0 ] && python3 Tools/appcast.py appcast.xml Resources/Info.plist "$$signature"
	@gh release create "v$(VERSION)" "$(RELSRC)/$(EXEC).dmg" --repo $(REPO) \
		--target "$$(git rev-parse HEAD)" --title "SigmaFlow $(VERSION)" --notes-file "$(RELNOTES)"
	@git commit -q -m "Appcast: SigmaFlow $(VERSION)" -- appcast.xml && git push -q origin HEAD:main
	@git worktree remove --force "$(RELSRC)"
	@echo "released SigmaFlow $(VERSION): every copy picks it up within a day"

## The website (site/), assembled outside this synced folder like everything else built here.
## GitHub Pages builds the same folder from .github/workflows/pages.yml.
SITE := $(STAGE)/site

site:
	@site/build.sh "$(SITE)"

site-preview: site
	@echo "http://localhost:8765"
	@python3 -m http.server 8765 --bind 127.0.0.1 -d "$(SITE)"

## The iPhone app (iOS/), built for the simulator. Its derived data sits in the build cache
## too, away from the synced folder. A real iPhone needs a signing team in Xcode first.
IOSPROJ    := iOS/SigmaFlow iPhone.xcodeproj
IOSDATA    := $(STAGE)/ios
IOSSIM     ?= iPhone 18 Pro
IOSAPP     := $(IOSDATA)/Build/Products/Debug-iphonesimulator/SigmaFlow.app

ios:
	xcodebuild -project "$(IOSPROJ)" -scheme "SigmaFlow iPhone" -destination 'platform=iOS Simulator,name=$(IOSSIM)' \
		-derivedDataPath "$(IOSDATA)" -quiet build

ios-run: ios
	-xcrun simctl boot "$(IOSSIM)"
	open -a Simulator
	xcrun simctl install "$(IOSSIM)" "$(IOSAPP)"
	xcrun simctl launch --terminate-running-process "$(IOSSIM)" com.grj.sigmaflow.iphone

clean:
	@rm -rf .build "$(STAGE)" "$(SCRATCH)"
