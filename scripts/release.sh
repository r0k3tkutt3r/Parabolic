#!/bin/bash
# Builds one release into <out-dir>: Parabolic-<version>.zip and the Sparkle appcast.xml for it.
# CI and local update tests both run this. Configuration comes from the environment:
#   SPARKLE_FEED_URL                 feed baked into the app (defaults to the one in project.yml)
#   DEVELOPER_ID_IDENTITY, APPLE_TEAM_ID   sign with Developer ID; otherwise the build is ad-hoc signed
#   APPLE_ID, APPLE_TEAM_ID, APPLE_APP_PASSWORD   notarize a Developer ID build
#   DOWNLOAD_URL_PREFIX              where the zip will be downloaded from, ending in /
#   SPARKLE_ED_PRIVATE_KEY           EdDSA key; otherwise the login keychain's dev.parabolic.Parabolic key
set -euo pipefail

if [[ $# -ne 2 ]]; then
    echo "usage: $0 <version> <out-dir>" >&2
    exit 2
fi
version=$1
mkdir -p "$2"
out=$(cd "$2" && pwd)
cd "$(dirname "$0")/.."

archive=build/Parabolic.xcarchive
zip="$out/Parabolic-$version.zip"
generate_appcast=build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast

xcodegen generate --quiet

# Sparkle compares CFBundleVersion, so it has to rise with every release.
settings=(MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$version")
[[ -n "${SPARKLE_FEED_URL:-}" ]] && settings+=(SPARKLE_FEED_URL="$SPARKLE_FEED_URL")

signed=false
if [[ -n "${DEVELOPER_ID_IDENTITY:-}" ]]; then
    : "${APPLE_TEAM_ID:?APPLE_TEAM_ID is required with DEVELOPER_ID_IDENTITY}"
    signed=true
    settings+=(CODE_SIGN_IDENTITY="$DEVELOPER_ID_IDENTITY" DEVELOPMENT_TEAM="$APPLE_TEAM_ID"
               ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp)
fi

rm -rf "$archive" build/export
xcodebuild archive -project Parabolic.xcodeproj -scheme Parabolic -configuration Release \
    -derivedDataPath build -archivePath "$archive" -skipPackagePluginValidation -quiet "${settings[@]}"

if $signed; then
    cat > build/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>developer-id</string>
	<key>signingStyle</key>
	<string>manual</string>
	<key>signingCertificate</key>
	<string>Developer ID Application</string>
	<key>teamID</key>
	<string>$APPLE_TEAM_ID</string>
</dict>
</plist>
PLIST
    xcodebuild -exportArchive -archivePath "$archive" -exportPath build/export \
        -exportOptionsPlist build/ExportOptions.plist -quiet
    app=build/export/Parabolic.app
else
    echo "warning: no DEVELOPER_ID_IDENTITY, so this build is ad-hoc signed and not notarized." >&2
    echo "warning: Gatekeeper will refuse it on other Macs until the user clears quarantine." >&2
    mkdir -p build/export
    cp -R "$archive/Products/Applications/Parabolic.app" build/export/
    app=build/export/Parabolic.app
fi

rm -f "$zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"

if $signed && [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" ]]; then
    xcrun notarytool submit "$zip" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
        --password "$APPLE_APP_PASSWORD" --wait
    xcrun stapler staple "$app"
    rm -f "$zip"
    ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
fi

appcast=("$generate_appcast")
[[ -n "${DOWNLOAD_URL_PREFIX:-}" ]] && appcast+=(--download-url-prefix "$DOWNLOAD_URL_PREFIX")
if [[ -n "${SPARKLE_ED_PRIVATE_KEY:-}" ]]; then
    printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "${appcast[@]}" --ed-key-file - "$out"
else
    "${appcast[@]}" --account dev.parabolic.Parabolic "$out"
fi

echo "Built $zip and $out/appcast.xml"
