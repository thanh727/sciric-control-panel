#!/bin/bash
set -euo pipefail
base="$(cd "$(dirname "$0")/.." && pwd -P)"
archive="${1:?Pass the SciRIC Core 0.1.9 release ZIP}"
output="${2:?Pass an output directory}"
test "$(uname -m)" = arm64
name=SciRIC-Core-0.1.9.zip
read -r expected filename < "$base/core-pin.sha256"
test "$filename" = "$name"
test "${#expected}" = 64
case "$expected" in *[!0-9a-f]*) exit 1;; esac
test "$(shasum -a 256 "$archive" | cut -d ' ' -f1)" = "$expected"
mkdir -p "$output"
output="$(cd "$output" && pwd -P)"
bundle="$output/SciRIC Open Beta.app"
test ! -e "$bundle"
stage="$(mktemp -d "$output/.build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
resources="$stage/app/Contents/Resources"
mkdir -p "$resources" "$stage/app/Contents/MacOS"
cp "$archive" "$resources/$name"
unzip -p "$archive" catalog/open-beta-capabilities.json > "$resources/open-beta-capabilities.json"
test -s "$resources/open-beta-capabilities.json"
cp "$base/Info.plist" "$stage/app/Contents/Info.plist"
cp -R "$base/Resources/." "$resources/"
cp "$base/scripts/"*.py "$resources/"
printf 'enum PublicCoreRelease { static let sha256 = "%s" }\n' "$expected" > "$stage/PublicCoreRelease.swift"
xcrun swiftc -O -target arm64-apple-macosx14.0 -module-cache-path "$output/.swift-cache" \
    -o "$stage/app/Contents/MacOS/SciRICControl" \
    "$base"/Sources/SciRICControl/*.swift "$stage/PublicCoreRelease.swift"
codesign --force --sign - "$stage/app"
codesign --verify --strict "$stage/app"
mv "$stage/app" "$bundle"
printf '%s\n' "$bundle"
