#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

make gen
xcodebuild -quiet -project Parabolic.xcodeproj -scheme Parabolic \
  -configuration Release -destination 'platform=macOS' -derivedDataPath build -skipPackagePluginValidation build

app="${INSTALL_DIR:-/Applications}/Parabolic.app"
rsync -a --delete build/Build/Products/Release/Parabolic.app/ "$app/"
codesign --verify --deep --strict "$app"
echo "Installed $app"
