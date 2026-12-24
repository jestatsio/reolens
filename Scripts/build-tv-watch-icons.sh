#!/usr/bin/env bash
# Draw the Apple TV and Watch icons with make-icon.swift.
# The Contents.json files are checked in. This only writes the PNGs.
set -euo pipefail
cd "$(dirname "$0")/.."

draw() { swift Scripts/make-icon.swift "$1" "$2" "$3" "$4/$5"; }

TV="AppiOS/TVOS/Assets.xcassets/AppIcon.brandassets"
for layer in Lens Back; do
    piece=$(echo "$layer" | tr '[:upper:]' '[:lower:]')
    draw 1280 768 "$piece" "$TV/App Store.imagestack/$layer.imagestacklayer/Content.imageset" 1x.png
    draw 400 240 "$piece" "$TV/Home.imagestack/$layer.imagestacklayer/Content.imageset" 1x.png
    draw 800 480 "$piece" "$TV/Home.imagestack/$layer.imagestacklayer/Content.imageset" 2x.png
done
draw 1920 720 flat "$TV/Top Shelf.imageset" 1x.png
draw 3840 1440 flat "$TV/Top Shelf.imageset" 2x.png
draw 2320 720 flat "$TV/Top Shelf Wide.imageset" 1x.png
draw 4640 1440 flat "$TV/Top Shelf Wide.imageset" 2x.png
draw 1024 1024 flat "AppiOS/Watch/Assets.xcassets/AppIcon.appiconset" icon-1024.png
