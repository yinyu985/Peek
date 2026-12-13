#!/bin/sh
set -eu
cd "$(dirname "$0")"
version=1.5.6
build_number=75
if [ "${RELEASE_TAG:-v$version}" != "v$version" ]; then
    echo "Release tag must match the app version: v$version" >&2
    exit 1
fi
# Each channel has a different signing identity. A release must never
# silently fall back to an ad-hoc build or create a replacement key.
pem=${PEEK_SIGN_PEM-"$HOME/.config/Peek-signing/identity.pem"}
suffix=
if [ -n "${DEVELOPER_ID_APPLICATION:-}${NOTARY_PROFILE:-}" ]; then
    : "${DEVELOPER_ID_APPLICATION:?Developer ID Application identity required}" "${NOTARY_PROFILE:?notarytool keychain profile required}"
    case "$DEVELOPER_ID_APPLICATION" in 'Developer ID Application: '*) ;; *) echo 'Expected Developer ID Application identity' >&2; exit 1;; esac
    channel=release
elif [ -f "$pem" ] || [ -n "${RELEASE_TAG:-}" ] || [ -n "${PEEK_SIGN_PEM:-}" ]; then
    channel=self-signed
    suffix=-self-signed
    signer=${PEEK_RCODESIGN:-rcodesign}
    if [ -z "${PEEK_RCODESIGN:-}" ] && [ -x .build/signing-tools/rcodesign ]; then
        signer="$PWD/.build/signing-tools/rcodesign"
    fi
    [ -r "$pem" ] || { echo "Peek release signing identity missing. Set PEEK_SIGN_PEM." >&2; exit 1; }
    command -v "$signer" >/dev/null || { echo 'Self-signed builds require rcodesign.' >&2; exit 1; }
    /usr/bin/openssl x509 -in "$pem" -checkend 0 -noout
    fingerprint=$(/usr/bin/openssl x509 -in "$pem" -outform der | shasum -a 1 | awk '{print $1}')
    [ "$fingerprint" = "9a6340888a0c4a4a555edb732a0109db60eed1ab" ] || { echo 'Wrong Peek signing certificate. Refusing to change identity.' >&2; exit 1; }
else
    channel=local
    echo 'No release identity configured. Building a development app only.' >&2
fi
mkdir -p .build
work=$(mktemp -d .build/compile.XXXXXX)
trap 'rm -rf "$work"' EXIT
mkdir "$work/artifacts"
sdk=$(xcrun --sdk macosx --show-sdk-path)
arch=arm64
app="$work/$arch/Peek.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -R Resources/en.lproj Resources/zh-Hans.lproj "$app/Contents/Resources/"
cp Resources/AppIcon-1024.png "$app/Contents/Resources/AppIcon-1024.png"
cp Resources/MenuBarIcon-64.png "$app/Contents/Resources/MenuBarIcon-64.png"
install -m 755 InstallUpdate.sh "$app/Contents/Resources/InstallUpdate.sh"
cp Resources/AppIcon.icns "$app/Contents/Resources/PeekIcon.icns"
xcrun swiftc -O -sdk "$sdk" -target "$arch-apple-macos13.0" \
    main.swift DiagnosticLog.swift RecoveryJournal.swift DockPresenceController.swift ApplicationRecallMemory.swift UpdateChecker.swift Localization.swift MainWindow.swift AppBinding.swift GlobalShortcutManager.swift WindowController.swift WindowSpaces.swift HoverController.swift PeekMark.swift \
    -o "$app/Contents/MacOS/Peek" -framework AppKit -framework ApplicationServices -framework Carbon -framework ServiceManagement
test "$(xcrun lipo -archs "$app/Contents/MacOS/Peek")" = "$arch"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleExecutable</key><string>Peek</string><key>CFBundleIdentifier</key><string>dev.local.Peek</string><key>CFBundleName</key><string>Peek</string><key>CFBundleDisplayName</key><string>Peek</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleDevelopmentRegion</key><string>en</string><key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array><key>PeekUpdateChannel</key><string>$channel</string><key>CFBundleVersion</key><string>$build_number</string><key>LSUIElement</key><true/><key>NSQuitAlwaysKeepsWindows</key><false/><key>CFBundleShortVersionString</key><string>$version</string><key>LSMinimumSystemVersion</key><string>13.0</string><key>CFBundleIconFile</key><string>PeekIcon</string><key>NSAccessibilityUsageDescription</key><string>允许 Peek 移动、收起和聚焦你选择的应用窗口。</string></dict></plist>
PLIST
if [ "$channel" = release ]; then
    codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$app"
    ditto -c -k --keepParent "$app" "$work/$arch.zip"
    xcrun notarytool submit "$work/$arch.zip" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
elif [ "$channel" = self-signed ]; then
    "$signer" sign -C /dev/null --pem-file "$pem" --timestamp-url none "$app"
    requirement="identifier \"dev.local.Peek\" and certificate root = H\"$fingerprint\""
    actual=$(codesign -d -r- "$app" 2>&1 | sed -n 's/^designated => //p')
    [ "$actual" = "$requirement" ] || { echo 'Missing certificate-based identity.' >&2; exit 1; }
    codesign --verify --strict -R "=$requirement" "$app"
else
    codesign --force --sign - --identifier dev.local.Peek "$app"
fi
codesign --verify --deep --strict "$app"

if [ "$channel" = local ]; then
    mkdir -p .build/local
    if [ -e .build/local/Peek.app ]; then mv .build/local/Peek.app "$work/old-local.app"; fi
    mv "$app" .build/local/Peek.app
    echo 'Built app/.build/local/Peek.app'
    exit 0
fi

staging="$work/$arch/dmg"
mkdir "$staging"
ditto "$app" "$staging/Peek.app"
ln -s /Applications "$staging/Applications"
archive="Peek-$version-$arch$suffix.dmg"
image="$work/artifacts/$archive"
hdiutil create -volname Peek -srcfolder "$staging" -format UDZO -fs HFS+ "$image"
if [ -n "${NOTARY_PROFILE:-}" ]; then
    codesign --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$image"
    xcrun notarytool submit "$image" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$image"
    xcrun stapler validate "$image"
fi
hdiutil verify "$image"
(cd "$work/artifacts" && shasum -a 256 "$archive" > "$archive.sha256")

# Replace the build only after the signed app and its archive pass verification.
mkdir -p ".build/$arch"
if [ -e ".build/$arch/Peek.app" ]; then
    mv ".build/$arch/Peek.app" "$work/previous.app"
fi
mv "$app" ".build/$arch/Peek.app"
mv "$work/artifacts/$archive" "$work/artifacts/$archive.sha256" .build/
printf 'Built app/.build/%s\n' "$archive"
