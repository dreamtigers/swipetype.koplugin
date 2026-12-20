#!/bin/sh
# Builds dist/swipetype.koplugin.zip: the plugin's top-level .lua files, dict/,
# README.md and LICENSE, under a single swipetype.koplugin/ directory.
# Usage, from the repository root: tools/build_release.sh
set -eu

out=dist/swipetype.koplugin.zip
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

dir="$stage/swipetype.koplugin"
mkdir -p "$dir/dict" dist
cp ./*.lua README.md LICENSE "$dir/"
cp dict/README.md dict/*.txt "$dir/dict/"

rm -f "$out"
(cd "$stage" && zip -qrX - swipetype.koplugin) > "$out"
echo "$out"
