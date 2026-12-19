#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
name='电脑瘦身.app'
target="build/$name"
if [[ -L build || -L "$target" ]]; then
    echo '构建目录或应用路径指向符号链接，已停止。' >&2
    exit 1
fi
mkdir -p build
stage=$(mktemp -d 'build/.slim.XXXXXXXX')
cleanup() {
    if [[ -d "$stage/previous.app" && ! -e "$target" ]]; then
        mv "$stage/previous.app" "$target" || return 1
    fi
    rm -rf "$stage"
}
trap cleanup EXIT

app="$stage/$name"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
plutil -lint scripts/Info.plist
cp scripts/Info.plist "$contents/Info.plist"
install -m 644 LICENSE "$contents/Resources/LICENSE"
xcrun swift scripts/Icon.swift "$stage/AppIcon.iconset"
iconutil -c icns -o "$contents/Resources/AppIcon.icns" "$stage/AppIcon.iconset"

flags=(--configuration release --arch arm64)
xcrun swift build "${flags[@]}" --product SlimApp
bin=$(xcrun swift build "${flags[@]}" --show-bin-path)
install -m 755 "$bin/SlimApp" "$contents/MacOS/SlimApp"
# Keep debug paths in local build products only.
xcrun strip -S "$contents/MacOS/SlimApp"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"

# Only replace a previous build of this app. Keep it until the new bundle is ready.
if [[ -e "$target" ]]; then
    key=CFBundleIdentifier
    expected=$(plutil -extract "$key" raw scripts/Info.plist)
    if [[ -L "$target" || $(plutil -extract "$key" raw "$target/Contents/Info.plist") != "$expected" ]]; then
        echo '无法确认已有应用的标识，已保留原文件。' >&2
        exit 1
    fi
    mv "$target" "$stage/previous.app"
fi
mv "$app" "$target"
printf '已构建 %s/%s\n' "$PWD" "$target"
