#!/bin/bash
# Render the app against an in-memory report on a Mac with screen capture access.
# Optional arguments select frames, e.g. bash scripts/screenshots.sh overview detail-dark
set -euo pipefail
cd "$(dirname "$0")/.."
qa=build/ui-qa
for path in build "$qa" "$qa/screens"; do
    if [[ -L "$path" ]]; then
        echo "拒绝写入符号链接目录 $path" >&2
        exit 1
    fi
    mkdir -p "$path"
done
tmp=$(mktemp -d "$qa/.render.XXXXXXXX")
trap 'if [[ -d "$tmp" ]]; then rm -r "$tmp"; fi' EXIT
flags=(-parse-as-library -swift-version 5 -package-name Slim)
xcrun swiftc "${flags[@]}" -enable-testing -emit-library -emit-module \
    -emit-module-path "$tmp/SlimCore.swiftmodule" -module-name SlimCore \
    Sources/SlimCore/*.swift -o "$tmp/libSlimCore.dylib"
app=()
for file in Sources/SlimApp/*.swift; do
    [[ "$file" == */App.swift ]] || app+=("$file")
done
xcrun swiftc "${flags[@]}" -I "$tmp" -L "$tmp" -lSlimCore \
    "${app[@]}" scripts/Render.swift -o "$tmp/Render"
"$tmp/Render" "$tmp/frame.png" "$qa/screens" "$@"
