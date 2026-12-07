APP := build/tmp.app
# cloudflared to ship inside the app; override with `make CLOUDFLARED=/path/to/it`.
CLOUDFLARED ?= $(shell command -v cloudflared)

.PHONY: app run install icon screenshots clean
app: AppIcon.icns
	@test -n "$(CLOUDFLARED)" || { echo "cloudflared not found: brew install cloudflared"; exit 1; }
	swift build -c release
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Helpers $(APP)/Contents/Resources
	cp .build/release/Tmp $(APP)/Contents/MacOS/Tmp
	cp -L $(CLOUDFLARED) $(APP)/Contents/Helpers/cloudflared
	cp Info.plist $(APP)/Contents/Info.plist
	cp AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	cp LICENSE $(APP)/Contents/Resources/LICENSE
	cp licenses/cloudflared-LICENSE $(APP)/Contents/Resources/cloudflared-LICENSE
	codesign --force --sign - $(APP)/Contents/Helpers/cloudflared
	codesign --force --sign - $(APP)

run: app
	-pkill -x Tmp
	@while pgrep -x Tmp >/dev/null; do sleep 0.1; done
	open $(APP)

# Copies the app to /Applications (where a login item belongs) and opens it.
# ditto copies over an existing tmp.app in place.
install: app
	-pkill -x Tmp
	@while pgrep -x Tmp >/dev/null; do sleep 0.1; done
	ditto $(APP) /Applications/tmp.app
	open /Applications/tmp.app

# The icon is generated, then committed; rerun after editing the script.
AppIcon.icns: scripts/make-icon.swift
	mkdir -p build/AppIcon.iconset
	swift scripts/make-icon.swift build/icon-1024.png
	for s in 16 32 128 256 512; do \
		sips -z $$s $$s build/icon-1024.png --out build/AppIcon.iconset/icon_$${s}x$${s}.png >/dev/null; \
		sips -z $$((s*2)) $$((s*2)) build/icon-1024.png --out build/AppIcon.iconset/icon_$${s}x$${s}@2x.png >/dev/null; \
	done
	iconutil -c icns build/AppIcon.iconset -o AppIcon.icns

icon: AppIcon.icns

clean:
	rm -rf .build build

# Renders docs/hero.png and docs/pages.png from sample data.
screenshots:
	TMP_SHOWCASE=1 swift test --filter ScreenshotTests
