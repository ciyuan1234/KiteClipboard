#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
project="$PWD"
output="$project/dist"
app="$output/KiteClipboard.app"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
architecture="$(uname -m)"
identity="${KITE_SIGN_IDENTITY:--}"
profile="${KITE_NOTARY_PROFILE:-}"
dmg="$output/KiteClipboard-$version-$architecture.dmg"

if [[ -n "$profile" && "$identity" == "-" ]]; then
    printf '%s\n' 'KITE_NOTARY_PROFILE requires a Developer ID Application identity.' >&2
    exit 1
fi

swift build -c release "$@"
binary="$(swift build -c release "$@" --show-bin-path)/KiteClipboard"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/kiteclipboard-package.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

bundle="$scratch/KiteClipboard.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$output"
cp "$binary" "$bundle/Contents/MacOS/KiteClipboard"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
swift scripts/render-app-icon.swift Resources/AppIcon.png "$bundle/Contents/Resources/AppIcon.icns"

if [[ "$identity" == "-" ]]; then
    codesign --force --sign - "$bundle"
else
    codesign --force --timestamp --options runtime --sign "$identity" "$bundle"
fi
codesign --verify --strict --verbose=2 "$bundle"
ditto "$bundle" "$app"

mkdir "$scratch/staging"
mv "$bundle" "$scratch/staging/"
ln -s /Applications "$scratch/staging/Applications"
image="$scratch/KiteClipboard.dmg"
hdiutil makehybrid -quiet -hfs -hfs-volume-name KiteClipboard \
    -hfs-openfolder "$scratch/staging" -o "$scratch/raw.dmg" "$scratch/staging"
hdiutil convert -quiet "$scratch/raw.dmg" -format UDZO -o "$image"
if [[ "$identity" != "-" ]]; then
    codesign --force --timestamp --sign "$identity" "$image"
fi
if [[ -n "$profile" ]]; then
    xcrun notarytool submit "$image" --keychain-profile "$profile" --wait
    xcrun stapler staple "$image"
    xcrun stapler validate "$image"
fi
hdiutil verify "$image"
mv -f "$image" "$dmg"

# Keep other architectures of this release, but remove superseded releases.
for artifact in "$output"/KiteClipboard-*-*.dmg; do
    [[ -f "$artifact" ]] || continue
    filename="${artifact##*/}"
    if [[ "$filename" =~ ^KiteClipboard-([0-9]+\.[0-9]+\.[0-9]+)-(arm64|x86_64)\.dmg$ \
          && "${BASH_REMATCH[1]}" != "$version" ]]; then
        rm -- "$artifact"
    fi
done

printf '\nApp: %s\nDMG: %s\n' "$app" "$dmg"
