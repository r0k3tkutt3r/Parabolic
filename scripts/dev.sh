#!/bin/bash
# Opens this checkout's Debug build beside the Parabolic you work in, without touching it.
# Each checkout gets its own app, bundle ID and data folder, so worktrees don't share a copy either.
set -euo pipefail
cd "$(dirname "$0")/.."

# The bridge's socket goes in the data folder, and macOS allows its path 103 bytes.
name=$(basename "$PWD" | tr -c 'A-Za-z0-9\n' '-' | cut -c1-20)
id=dev.parabolic.dev.$name
home=$HOME/.parabolic-dev/$name
app=$PWD/build/dev/Parabolic.app
running() { pgrep -f "^$app/Contents/MacOS/Parabolic Dev"; }

if running >/dev/null; then
    running | xargs kill
    while running >/dev/null; do sleep 0.1; done
fi

rm -rf "$app"
mkdir -p build/dev "$home"
cp -Rc build/Build/Products/Debug/Parabolic.app "$app"
# Its own process name, so `pkill -x Parabolic` can't mean this one.
mv "$app/Contents/MacOS/Parabolic" "$app/Contents/MacOS/Parabolic Dev"
plutil -replace CFBundleExecutable -string "Parabolic Dev" "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$id" "$app/Contents/Info.plist"
for key in CFBundleName CFBundleDisplayName; do
    plutil -replace $key -string "Parabolic Dev ($name)" "$app/Contents/Info.plist"
done
codesign --force --sign - --preserve-metadata=entitlements "$app" 2>/dev/null

# A new copy starts in a scratch repo: agents can't use the folder picker in the background.
data="$home/Library/Application Support/Parabolic"
if [[ ! -e "$data/workspaces.json" ]]; then
    git init -q "$home/scratch"
    mkdir -p "$data"
    echo "{\"agents\": [], \"workspaces\": [{\"folder\": \"file://$home/scratch/\", \"id\": \"$(uuidgen)\"}]}" > "$data/workspaces.json"
fi

# `open` hands on its environment, and an agent's would make the copy's own agents think they are its children.
env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" SHELL="$SHELL" TMPDIR="$TMPDIR" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /usr/bin/open -g -n "$app" --env CFFIXED_USER_HOME="$home"

# A copy that finds its data folder in use quits after 2 seconds.
sleep 4
pid=$(running) || { echo "The dev copy quit right after launch. Is another one using $home?" >&2; exit 1; }
echo "Opened $app"
echo "pid $pid, bundle ID $id, data in $data"
