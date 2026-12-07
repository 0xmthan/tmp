APP := build/tmp.app
# cloudflared to ship inside the app; override with `make CLOUDFLARED=/path/to/it`.
CLOUDFLARED ?= $(shell command -v cloudflared)

.PHONY: app run clean
app:
	@test -n "$(CLOUDFLARED)" || { echo "cloudflared not found: brew install cloudflared"; exit 1; }
	swift build -c release
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Helpers
	cp .build/release/Tmp $(APP)/Contents/MacOS/Tmp
	cp -L $(CLOUDFLARED) $(APP)/Contents/Helpers/cloudflared
	cp Info.plist $(APP)/Contents/Info.plist
	codesign --force --sign - $(APP)/Contents/Helpers/cloudflared
	codesign --force --sign - $(APP)

run: app
	-pkill -x Tmp
	@while pgrep -x Tmp >/dev/null; do sleep 0.1; done
	open $(APP)

clean:
	rm -rf .build build
