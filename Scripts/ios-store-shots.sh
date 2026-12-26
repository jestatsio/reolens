#!/usr/bin/env bash
# Capture App Store Connect screenshots for iPhone (6.9", 1320x2868) and
# iPad (13" landscape, 2752x2064) from Demo Home using Xcode simulators.
#
# Output: build-shots/app-store/*.jpg (gitignored, no alpha channel).
# Verifies every output file's exact pixel dimensions and hasAlpha == no.

set -euo pipefail

cd "$(dirname "$0")/.."

if ! xcrun simctl help >/dev/null 2>&1; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

OUT_DIR="build-shots/app-store"
WORK_DIR=$(mktemp -d)
OVERRIDDEN_UDIDS=()

cleanup() {
    for udid in "${OVERRIDDEN_UDIDS[@]+"${OVERRIDDEN_UDIDS[@]}"}"; do
        xcrun simctl status_bar "$udid" clear 2>/dev/null || true
    done
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

find_simulator() {
    local target_name="$1"
    xcrun simctl list devices available -j | python3 -c '
import json, sys
target = sys.argv[1]
data = json.load(sys.stdin)
matches = []
for rt, devs in data.get("devices", {}).items():
    if "iOS" not in rt:
        continue
    for d in devs:
        if d.get("name") == target and d.get("isAvailable", True):
            matches.append((rt, d["udid"]))
matches.sort(reverse=True)
if matches:
    print(matches[0][1])
' "$target_name"
}

capture_device() {
    local device_name="$1"
    local slug="$2"
    local expected_w="$3"
    local expected_h="$4"

    local udid
    udid=$(find_simulator "$device_name")
    if [[ -z "$udid" ]]; then
        echo "ERROR: available simulator '$device_name' not found" >&2
        exit 1
    fi

    echo "==> Booting $device_name ($udid)"
    xcrun simctl boot "$udid" 2>/dev/null || true
    xcrun simctl bootstatus "$udid" -b

    OVERRIDDEN_UDIDS+=("$udid")
    xcrun simctl status_bar "$udid" override \
        --time "9:41" \
        --dataNetwork wifi \
        --wifiMode active \
        --wifiBars 3 \
        --cellularMode active \
        --cellularBars 4 \
        --batteryState charged \
        --batteryLevel 100

    local result_bundle="$WORK_DIR/${slug}.xcresult"
    local export_dir="$WORK_DIR/${slug}-attachments"
    local log_file="$WORK_DIR/${slug}-xcodebuild.log"

    echo "==> Running StoreShotsTests on $device_name"
    if ! TEST_RUNNER_REOLENS_CAPTURE_STORE_SHOTS=1 xcodebuild test \
        -project AppiOS/ReolensiOS.xcodeproj \
        -scheme ReolensiOS \
        -sdk iphonesimulator \
        -destination "platform=iOS Simulator,id=$udid" \
        -derivedDataPath "$WORK_DIR/dd" \
        -resultBundlePath "$result_bundle" \
        -only-testing:ReolensiOSUITests/StoreShotsTests/testCaptureStoreScreenshots \
        CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- \
        > "$log_file" 2>&1; then
        echo "ERROR: StoreShotsTests failed on $device_name (tail of $log_file):" >&2
        tail -n 40 "$log_file" >&2
        exit 1
    fi

    mkdir -p "$export_dir"
    xcrun xcresulttool export attachments --path "$result_bundle" --output-path "$export_dir" >/dev/null

    python3 - "$export_dir" "$OUT_DIR" "$slug" <<'PY'
import json, pathlib, subprocess, sys

export_dir = pathlib.Path(sys.argv[1])
out_dir = pathlib.Path(sys.argv[2])
slug = sys.argv[3]
manifest = json.loads((export_dir / "manifest.json").read_text())

exported = 0
for entry in manifest:
    for att in entry.get("attachments", []):
        suggested = att.get("suggestedHumanReadableName", "")
        exported_file = att.get("exportedFileName", "")
        if not exported_file:
            continue
        stem = suggested
        # Strip trailing suffixes Xcode adds such as _0_<UUID>.png
        if f"-{slug}-" in stem:
            # Find matching prefix like 01-iphone-live
            for part in stem.split("_"):
                if f"-{slug}-" in part:
                    stem = part.removesuffix(".png")
                    break
        elif not stem.startswith(("01-", "02-", "03-", "04-", "05-")):
            continue
        src = export_dir / exported_file
        if not src.exists():
            continue
        dst = out_dir / f"{stem}.jpg"
        subprocess.run(
            ["sips", "-s", "format", "jpeg", "-s", "formatOptions", "92", str(src), "--out", str(dst)],
            check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        # XCUIScreen on a landscapeLeft iPad simulator writes the framebuffer
        # rotated 90 degrees clockwise (2064x2752); rotate 270 clockwise to
        # bake true upright landscape pixels (2752x2064).
        if slug == "ipad":
            dims = subprocess.check_output(
                ["sips", "-g", "pixelWidth", "-g", "pixelHeight", str(dst)], text=True
            )
            w = next((int(line.split()[-1]) for line in dims.splitlines() if "pixelWidth" in line), 0)
            h = next((int(line.split()[-1]) for line in dims.splitlines() if "pixelHeight" in line), 0)
            if h > w:
                subprocess.run(
                    ["sips", "-r", "270", str(dst)],
                    check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                )
        exported += 1

if exported == 0:
    print(f"ERROR: no screenshots exported for {slug}", file=sys.stderr)
    sys.exit(1)
print(f"    exported {exported} screenshot(s) for {slug}")
PY

    local count=0
    for jpg in "$OUT_DIR"/*-"${slug}"-*.jpg; do
        [[ -f "$jpg" ]] || continue
        count=$((count + 1))
        local w h alpha
        w=$(sips -g pixelWidth "$jpg" 2>/dev/null | awk '/pixelWidth/ {print $2}')
        h=$(sips -g pixelHeight "$jpg" 2>/dev/null | awk '/pixelHeight/ {print $2}')
        alpha=$(sips -g hasAlpha "$jpg" 2>/dev/null | awk '/hasAlpha/ {print $2}')
        printf "    %-28s %sx%s  hasAlpha=%s\n" "$(basename "$jpg")" "$w" "$h" "$alpha"
        if [[ "$w" != "$expected_w" || "$h" != "$expected_h" || "$alpha" != "no" ]]; then
            echo "ERROR: $jpg failed validation (expected ${expected_w}x${expected_h} hasAlpha=no)" >&2
            exit 1
        fi
    done
    if [[ "$count" -eq 0 ]]; then
        echo "ERROR: no output JPEGs matched *-${slug}-*.jpg in $OUT_DIR" >&2
        exit 1
    fi
}

echo "==> Regenerating AppiOS/ReolensiOS.xcodeproj"
(cd AppiOS && xcodegen generate >/dev/null)

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

capture_device "iPhone 18 Pro Max" "iphone" 1320 2868
capture_device "iPad Pro 13-inch (M5)" "ipad" 2752 2064

echo "==> All screenshots verified in $OUT_DIR"
