APP := build/Build/Products/Debug/Parabolic.app
# This checkout's build only: by name, it would also end the installed app and every agent in it.
RUNNING := "^$(CURDIR)/$(APP)/Contents/MacOS/Parabolic"

.PHONY: gen build test dev run clean

gen:
	xcodegen generate --quiet

build: gen
	xcodebuild -project Parabolic.xcodeproj -scheme Parabolic -configuration Debug -derivedDataPath build \
		-skipPackagePluginValidation -quiet build

test:
	cd ParabolicKit && swift test

dev: build
	scripts/dev.sh

run: build
	pkill -f $(RUNNING) || true
	@# Opened while the old copy is still going, the new one wouldn't start.
	for i in $$(seq 100); do pgrep -f $(RUNNING) >/dev/null || break; sleep 0.1; done
	open $(APP)

clean:
	rm -rf build Parabolic.xcodeproj ParabolicKit/.build
