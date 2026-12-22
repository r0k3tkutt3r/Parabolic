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
	-pkill -x Parabolic
	open $(APP)

clean:
	rm -rf build Parabolic.xcodeproj ParabolicKit/.build
