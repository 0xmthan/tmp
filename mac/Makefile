APP := build/tmp.app

.PHONY: app run clean
app:
	swift build -c release
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS
	cp .build/release/Tmp $(APP)/Contents/MacOS/Tmp
	cp Info.plist $(APP)/Contents/Info.plist
	codesign --force --sign - $(APP)

run: app
	open $(APP)

clean:
	rm -rf .build build
