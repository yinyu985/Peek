#!/bin/bash
# Private helper shipped with Peek. The running app passes a verified DMG on stdin.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
[[ $# == 4 && $1 == /*.app && $4 =~ ^[0-9a-f]{64}$ ]] || exit 2
installed=$1
current=$2
next=$3
hash=$4
parent=$PPID
directory=$(dirname "$installed")
lock="$directory/.peek-update.lock"
work=$(mktemp -d "$directory/.peek-update.XXXXXXXX")
candidate="$work/Peek.app"
mounted=false
locked=false
restart=false

finish() {
    local result=$?
    if "$mounted"; then hdiutil detach "$work/volume" -quiet || exit 1; fi
    if "$restart"; then
        if [[ -d "$work/previous.app" ]]; then
            if [[ -e "$installed" ]]; then mv "$installed" "$work/failed.app" || exit 1; fi
            mv "$work/previous.app" "$installed" || exit 1
        fi
        open -n "$installed" --args --peek-update-failed || result=1
    fi
    if "$locked"; then rm -f "$lock"; fi
    rm -rf "$work"
    exit "$result"
}
trap finish EXIT

cat > "$work/update.dmg"
[[ $(shasum -a 256 "$work/update.dmg" | cut -d' ' -f1) == "$hash" ]] || exit 1
mkdir "$work/volume"
hdiutil attach "$work/update.dmg" -readonly -verify -nobrowse -noautoopen -mountpoint "$work/volume" -quiet
mounted=true
[[ -d "$work/volume/Peek.app" && ! -L "$work/volume/Peek.app" ]] || exit 1
ditto "$work/volume/Peek.app" "$candidate"
hdiutil detach "$work/volume" -quiet
mounted=false

shlock -p "$$" -f "$lock"
locked=true
version() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist"; }
requirement() { codesign -d -r- "$1" 2>&1 | sed -n 's/^designated => //p'; }
[[ $(version "$installed") == "$current" && $(version "$candidate") == "$next" ]] || exit 1
identity=$(requirement "$installed")
[[ -n "$identity" && $(requirement "$candidate") == "$identity" ]] || exit 1
for app in "$installed" "$candidate"; do
    codesign --verify --strict --deep -R "=identifier \"dev.local.Peek\" and ($identity)" "$app"
done

# Peek's SIGTERM handler requests a normal quit. It can refuse if window
# recovery could not be saved. Never force-quit or replace a running copy.
[[ $(ps -ww -p "$parent" -o comm=) == "$installed/Contents/MacOS/Peek" ]] || exit 1
kill -TERM "$parent"
for ((i=0; i<300; i++)); do
    if ! kill -0 "$parent" 2>/dev/null; then break; fi
    sleep 0.1
done
if kill -0 "$parent" 2>/dev/null; then exit 1; fi

restart=true
mv "$installed" "$work/previous.app"
mv "$candidate" "$installed"
open -n "$installed"
restart=false
