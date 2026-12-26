#!/bin/bash
set -euo pipefail
base="$(cd "$(dirname "$0")/.." && pwd -P)"
test "$#" = 6
profile_home="$1"
codex_home="$2"
state="$3"
app="$4"
codex_cli="$5"
desktop_cli="$6"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
read -r expected _ < "$base/core-pin.sha256"
printf 'enum PublicCoreRelease { static let sha256 = "%s" }\n' "$expected" > "$stage/PublicCoreRelease.swift"
sources=()
for file in "$base"/Sources/SciRICControl/*.swift; do
    if [[ "$file" != */SciRICMain.swift ]]; then
        sources+=("$file")
    fi
done
xcrun swiftc -target arm64-apple-macosx14.0 -module-cache-path "$stage/cache" -o "$stage/check" \
    "${sources[@]}" "$stage/PublicCoreRelease.swift" "$base/Tests/PanelRuntimeChecks.swift"
"$stage/check" "$profile_home" "$codex_home" "$state" "$app/Contents/Resources" "$codex_cli" "$desktop_cli"
