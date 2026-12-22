APP := build/Build/Products/Debug/Parabolic.app

.PHONY: gen build test run clean

gen:
	xcodegen generate --quiet

build: gen
	xcodebuild -project Parabolic.xcodeproj -scheme Parabolic -configuration Debug -derivedDataPath build \
		-skipPackagePluginValidation -quiet build

test:
	cd ParabolicKit && swift test

run: build
	pkill -x Parabolic || true
	@# Opened while the old copy is still going, the new one wouldn't start.
	for i in $$(seq 100); do pgrep -x Parabolic >/dev/null || break; sleep 0.1; done
	open $(APP)

clean:
	rm -rf build Parabolic.xcodeproj ParabolicKit/.build
