#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREVIEW="${RUNNER_TEMP}/NEU-Lumen-ui-validation"
OUTPUT="$ROOT/build/ui-preview"
# Never package stale screenshots from a previous attempt.
rm -rf "$OUTPUT"
mkdir -p "$OUTPUT"
python3 "$ROOT/scripts/prepare_ui_validation.py" "$PREVIEW"
SDK_VERSION="$(xcrun --sdk iphonesimulator --show-sdk-version)"
SIM_ID="$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys

sdk = tuple(map(int, sys.argv[1].split("."))) + (0, 0)
devices = json.load(sys.stdin)["devices"]
candidates = []
for runtime, models in devices.items():
    version = re.search(r"\.iOS-(\d+(?:-\d+)*)$", runtime)
    if version is None:
        continue
    version = (tuple(map(int, version[1].split("-"))) + (0, 0))[:3]
    if version[0] != sdk[0] or version > sdk[:3]:
        continue
    for model in models:
        name = model["name"]
        iphone = re.fullmatch(r"iPhone (\d+)(?: (Pro(?: Max)?|Plus))?", name)
        if iphone and (int(iphone[1]) >= 15 or (iphone[1] == "14" and "Pro" in (iphone[2] or ""))):
            candidates.append((version, name == "iPhone 17", name, model["udid"]))
print(max(candidates)[-1] if candidates else "")
' "$SDK_VERSION")"
if [[ -z "$SIM_ID" ]]; then
  echo "No available iPhone simulator with Dynamic Island for SDK $SDK_VERSION" >&2
  exit 1
fi
xcrun simctl list devices available -j | python3 -c '
import json, sys
all_devices = json.load(sys.stdin)["devices"]
for runtime, devices in all_devices.items():
    for device in devices:
        if device["udid"] == sys.argv[1]:
            print(json.dumps({"name": device["name"], "runtime": runtime, "udid": device["udid"]}))
            sys.exit(0)
sys.exit("Selected simulator is missing")
' "$SIM_ID" > "$OUTPUT/simulator-device.json"
xcrun simctl boot "$SIM_ID" || true
if ! xcrun simctl bootstatus "$SIM_ID" -b; then
  echo "Simulator failed to become ready" >&2
  exit 1
fi
# securityd/WidgetKit must see each binary's own simulated application identity.
# This is a disposable unsigned simulator fixture, not the device archive.
python3 "$ROOT/scripts/island_sim_identity.py" prepare "$PREVIEW"
xcodebuild build -project "$PREVIEW/NEU-Lumen.xcodeproj" -scheme NEU-Lumen \
  -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' "ARCHS=$(uname -m)" \
  -derivedDataPath "$PREVIEW/DerivedData" CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO \
  "OTHER_LDFLAGS=\$(inherited) -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __entitlements -Xlinker \$(SRCROOT)/sim-entitlements/\$(PRODUCT_BUNDLE_IDENTIFIER).plist" \
  2>&1 | tee "$OUTPUT/simulator-build.log"
APP_PATH="$PREVIEW/DerivedData/Build/Products/Debug-iphonesimulator/NEU-Lumen.app"
python3 "$ROOT/scripts/check_live_activity_bundle.py" "$APP_PATH"
python3 "$ROOT/scripts/island_sim_identity.py" verify "$APP_PATH"
xcrun simctl install "$SIM_ID" "$APP_PATH"
CONTAINER="$(xcrun simctl get_app_container "$SIM_ID" edu.neu.lumen data)"
# Per-run markers are sourced from the SAME exact packaging allowlist.
while IFS= read -r CHECK; do
  rm -f "$CONTAINER/Documents/$CHECK"
done < <(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); from package_ui_preview import CHECKS; print("\n".join(CHECKS))' "$ROOT/scripts")
rm -f "$CONTAINER/Documents/download-save.txt"
wait_ui_marker() {
  local NAME="$1" LIMIT="${2:-120}"
  for _ in $(seq 1 "$LIMIT"); do
    if [[ -f "$CONTAINER/Documents/$NAME" ]]; then break; fi
    sleep 1
  done
  if [[ ! -f "$CONTAINER/Documents/$NAME" ]]; then
    echo "Missing current simulator check: $NAME" >&2
    xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/failed-${NAME%.txt}.png" || true
    for DIAGNOSTIC in ecode-diagnostics.txt telephone-diagnostics.txt; do
      if [[ -f "$CONTAINER/Documents/$DIAGNOSTIC" ]]; then
        cp "$CONTAINER/Documents/$DIAGNOSTIC" "$OUTPUT/$DIAGNOSTIC"
        cat "$OUTPUT/$DIAGNOSTIC"
      fi
    done
    exit 1
  fi
  cp "$CONTAINER/Documents/$NAME" "$OUTPUT/$NAME"
  cat "$OUTPUT/$NAME"
  if ! python3 -c 'from pathlib import Path; import sys; t=Path(sys.argv[1]).read_text(); assert t.startswith("PASS:") and not any(s.startswith("FAIL:") for s in t.splitlines())' "$OUTPUT/$NAME"; then
    xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/failed-${NAME%.txt}.png" || true
    exit 1
  fi
}
python3 "$ROOT/scripts/ui_fixture_server.py" "$PREVIEW/fixtures" > "$OUTPUT/server.log" 2>&1 &
SERVER_PID=$!
trap 'kill "$SERVER_PID" || true' EXIT
launch_screenshot_page() {
  local SCREEN="$1"
  shift
  # Stop the previous writer before removing its marker.
  xcrun simctl terminate "$SIM_ID" edu.neu.lumen >/dev/null 2>&1 || true
  rm -f "$CONTAINER/Documents/screen-ready.txt"
  case "$SCREEN" in
    haptics-checks) rm -f "$CONTAINER/Documents/haptics-checks.txt" "$CONTAINER/Documents/haptics-evidence.json" ;;
    campus-journey) rm -f "$CONTAINER/Documents/campus-entrances-screenshot.txt" ;;
    services-art) rm -f "$CONTAINER/Documents/services-panel-state.txt" ;;
    native-affairs) rm -f "$CONTAINER/Documents/affairs-page-state.txt" ;;
    native-downloads) rm -f "$CONTAINER/Documents/download-screenshot.txt" ;;
  esac
  xcrun simctl launch --terminate-running-process "$SIM_ID" edu.neu.lumen "--screen=$SCREEN" "$@"
  wait_ui_marker screen-ready.txt 60
  grep -Fxq "PASS: screenshot page mounted $SCREEN" "$OUTPUT/screen-ready.txt"
  # The mount marker alone does not verify the journey store. Both profiles need its native result.
  if [[ "$SCREEN" == campus-journey ]]; then wait_ui_marker campus-entrances-screenshot.txt 60; fi
}
capture_dark_affairs_page() {
  launch_screenshot_page native-affairs
  wait_ui_marker affairs-page-state.txt 60
  sleep 1
  xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/native-affairs-dark.png"
}
xcrun simctl status_bar "$SIM_ID" override --time "9:41" --batteryState charged --batteryLevel 100
xcrun simctl ui "$SIM_ID" appearance light
# These actual production UIKit pages and lifecycle checks run before either profile.
launch_screenshot_page haptics-checks
wait_ui_marker haptics-checks.txt 90
cp "$CONTAINER/Documents/haptics-evidence.json" "$OUTPUT/haptics-evidence.json"
for HAPTIC_SCREEN in haptics-about haptics-ocean haptics-credits; do
  launch_screenshot_page "$HAPTIC_SCREEN"
  xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/$HAPTIC_SCREEN-light.png"
done
xcrun simctl ui "$SIM_ID" appearance dark
launch_screenshot_page haptics-about
xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/haptics-about-dark.png"
xcrun simctl ui "$SIM_ID" appearance light
launch_screenshot_page haptics-about --haptics-ax
xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/haptics-about-ax-light.png"
if [[ "${UI_PREVIEW_PROFILE:-full}" == nightly ]]; then
  # Nightly captures the current app and changed native services, without the
  # full browser/persistence/ActivityKit matrix used by formal releases.
  for SCREEN in home card schedule services academic-center native-analysis services-art native-map campus-journey; do
    launch_screenshot_page "$SCREEN"
    case "$SCREEN" in
      academic-center) wait_ui_marker academic-center-screenshot.txt 60 ;;
      native-map) wait_ui_marker map-datum-screenshot.txt 60 ;;
      services-art)
        wait_ui_marker services-panel-state.txt 60
        cp "$OUTPUT/services-panel-state.txt" "$OUTPUT/services-panel-light-state.txt" ;;
    esac
    sleep 1
    xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/$SCREEN-light.png"
  done
  xcrun simctl ui "$SIM_ID" appearance dark
  launch_screenshot_page services-art
  wait_ui_marker services-panel-state.txt 60
  cp "$OUTPUT/services-panel-state.txt" "$OUTPUT/services-panel-dark-state.txt"
  sleep 1
  xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/services-art-dark.png"
  capture_dark_affairs_page
  xcrun simctl ui "$SIM_ID" appearance light
  sleep 1
  xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/native-affairs-light.png"
  exit 0
fi
for SCREEN in native-ecode home home-nanhu campus-journey schedule services services-directory services-art grades mooc chaoxing card profile favorites holidays calendar live-activity live-activity-custom native-payment native-electricity native-bills native-analysis native-map indoor-navigation indoor-route indoor-points native-library native-telephone native-vpn native-affairs native-mail native-news native-agenda native-downloads notifications; do
  launch_screenshot_page "$SCREEN"
  if [[ "$SCREEN" == "native-ecode" ]]; then wait_ui_marker ecode-screenshot.txt 60; fi
  if [[ "$SCREEN" == "native-telephone" ]]; then wait_ui_marker telephone-screenshot.txt 60; fi
  if [[ "$SCREEN" == "indoor-navigation" ]]; then wait_ui_marker indoor-navigation-screenshot.txt 60; fi
  if [[ "$SCREEN" == "indoor-route" ]]; then wait_ui_marker indoor-route-screenshot.txt 60; fi
  if [[ "$SCREEN" == "indoor-points" ]]; then wait_ui_marker indoor-points-screenshot.txt 60; fi
  if [[ "$SCREEN" == "native-vpn" ]]; then wait_ui_marker vpn-directory-screenshot.txt 60; fi
  if [[ "$SCREEN" == "native-map" ]]; then wait_ui_marker map-datum-screenshot.txt 60; fi
  if [[ "$SCREEN" == "native-affairs" ]]; then wait_ui_marker affairs-page-state.txt 60; fi
  if [[ "$SCREEN" == "services-art" ]]; then
    wait_ui_marker services-panel-state.txt 60
    cp "$OUTPUT/services-panel-state.txt" "$OUTPUT/services-panel-light-state.txt"
  fi
  sleep 1
  xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/$SCREEN-light.png"
done

# Actual production shared lower-region views, not a drawn Dynamic Island mock.
# All widths are 330/350/370pt with 100pt lower regions; captions explicitly exclude system/device claims.
for KIND in nextCourse cardBalance netBalance electricBalance assignments planner dayOverview academicOverview custom ax-stale; do
  launch_screenshot_page "live-expanded-$KIND"
  sleep 1
  xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/live-expanded-$KIND-light.png"
done

# Actual native academic pages with explicit DEBUG-only account-scoped synthetic seed.
for SCREEN in academic-center academic-calendar academic-plan academic-services academic-exams; do
  launch_screenshot_page "$SCREEN"
  wait_ui_marker "$SCREEN-screenshot.txt" 60
  sleep 1
  xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/$SCREEN-light.png"
done

# Use the production reader and content world in REAL WKWebView with synthetic localhost identity.
xcrun simctl launch --terminate-running-process "$SIM_ID" edu.neu.lumen --academic-web-sync-checks
wait_ui_marker academic-web-sync-checks.txt 120

# Host REAL shared views and REAL metric Layout/Text and assert actual rendered sibling bounds.
xcrun simctl launch --terminate-running-process "$SIM_ID" edu.neu.lumen --live-activity-layout-checks
wait_ui_marker live-activity-layout-checks.txt 180

# Existing real running download list, not a static mock.
xcrun simctl terminate "$SIM_ID" edu.neu.lumen >/dev/null 2>&1 || true
rm -f "$CONTAINER/Documents/download-screenshot.txt"
xcrun simctl launch --terminate-running-process "$SIM_ID" edu.neu.lumen --screen=downloads
for _ in $(seq 1 60); do
  if [[ -f "$CONTAINER/Documents/download-screenshot.txt" ]]; then break; fi
  sleep 0.25
done
cp "$CONTAINER/Documents/download-screenshot.txt" "$OUTPUT/download-screenshot.txt"
python3 -c 'from pathlib import Path; import sys; assert Path(sys.argv[1]).read_text().startswith("PASS:")' "$OUTPUT/download-screenshot.txt"
sleep 1
xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/downloads-light.png"

xcrun simctl ui "$SIM_ID" appearance dark
launch_screenshot_page home
sleep 1
xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/home-dark.png"
launch_screenshot_page services-art
wait_ui_marker services-panel-state.txt 60
cp "$OUTPUT/services-panel-state.txt" "$OUTPUT/services-panel-dark-state.txt"
sleep 1
xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/services-art-dark.png"
capture_dark_affairs_page
for DARK_SCREEN in profile live-activity; do
  launch_screenshot_page "$DARK_SCREEN"
  sleep 1
  xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/$DARK_SCREEN-dark.png"
done
xcrun simctl ui "$SIM_ID" appearance light
xcrun simctl launch --terminate-running-process "$SIM_ID" edu.neu.lumen --screen=browser --browser-checks
CONTAINER="$(xcrun simctl get_app_container "$SIM_ID" edu.neu.lumen data)"
for _ in $(seq 1 120); do
  if [[ -f "$CONTAINER/Documents/browser-checks.txt" ]]; then break; fi
  sleep 1
done
xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/browser-light.png"
xcrun simctl ui "$SIM_ID" appearance dark
sleep 2
xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/browser-dark.png"
cp "$CONTAINER/Documents/browser-checks.txt" "$OUTPUT/browser-checks.txt"
cat "$OUTPUT/browser-checks.txt"
grep -q "^PASS:" "$OUTPUT/browser-checks.txt"

xcrun simctl ui "$SIM_ID" appearance light
xcrun simctl launch --terminate-running-process "$SIM_ID" edu.neu.lumen --download-checks
for _ in $(seq 1 120); do
  if [[ -f "$CONTAINER/Documents/download-checks.txt" ]]; then break; fi
  sleep 1
done
cp "$CONTAINER/Documents/download-checks.txt" "$OUTPUT/download-checks.txt"
cat "$OUTPUT/download-checks.txt"
python3 -c 'from pathlib import Path; import sys; assert Path(sys.argv[1]).read_text().startswith("PASS:")' "$OUTPUT/download-checks.txt"

# Real process termination between a completed WKDownload and an unfinished one.
xcrun simctl launch --terminate-running-process "$SIM_ID" edu.neu.lumen --download-save-check
for _ in $(seq 1 200); do
  if [[ -f "$CONTAINER/Documents/download-save.txt" ]]; then break; fi
  sleep 0.1
done
cp "$CONTAINER/Documents/download-save.txt" "$OUTPUT/download-save.txt"
python3 -c 'from pathlib import Path; import sys; assert Path(sys.argv[1]).read_text().startswith("READY:")' "$OUTPUT/download-save.txt"
xcrun simctl terminate "$SIM_ID" edu.neu.lumen
xcrun simctl launch "$SIM_ID" edu.neu.lumen --download-restore-check
for _ in $(seq 1 60); do
  if [[ -f "$CONTAINER/Documents/download-restore.txt" ]]; then break; fi
  sleep 0.25
done
cp "$CONTAINER/Documents/download-restore.txt" "$OUTPUT/download-restore.txt"
cat "$OUTPUT/download-restore.txt"
python3 -c 'from pathlib import Path; import sys; assert Path(sys.argv[1]).read_text().startswith("PASS:")' "$OUTPUT/download-restore.txt"

xcrun simctl ui "$SIM_ID" appearance light
xcrun simctl launch --terminate-running-process "$SIM_ID" edu.neu.lumen --live-activity-data-checks
for _ in $(seq 1 30); do
  if [[ -f "$CONTAINER/Documents/live-activity-data-checks.txt" ]]; then break; fi
  sleep 1
done
cp "$CONTAINER/Documents/live-activity-data-checks.txt" "$OUTPUT/live-activity-data-checks.txt"
cat "$OUTPUT/live-activity-data-checks.txt"
python3 -c 'from pathlib import Path; import sys; assert Path(sys.argv[1]).read_text().startswith("PASS:")' "$OUTPUT/live-activity-data-checks.txt"

# 真正终止并重新启动 App，验证 iOS Keychain 跨进程保存与清除会话。
for STAGE in save restore; do
  xcrun simctl launch --terminate-running-process "$SIM_ID" edu.neu.lumen "--learning-${STAGE}-check"
  for _ in $(seq 1 60); do
    if [[ -f "$CONTAINER/Documents/learning-${STAGE}.txt" ]]; then break; fi
    sleep 1
  done
  cp "$CONTAINER/Documents/learning-${STAGE}.txt" "$OUTPUT/learning-${STAGE}.txt"
  cat "$OUTPUT/learning-${STAGE}.txt"
  grep -q "^PASS:" "$OUTPUT/learning-${STAGE}.txt"
done

for STAGE in save restore; do
  xcrun simctl launch --terminate-running-process "$SIM_ID" edu.neu.lumen "--session-${STAGE}-check"
  for _ in $(seq 1 30); do
    if [[ -f "$CONTAINER/Documents/session-${STAGE}.txt" ]]; then break; fi
    sleep 1
  done
  cp "$CONTAINER/Documents/session-${STAGE}.txt" "$OUTPUT/session-${STAGE}.txt"
  cat "$OUTPUT/session-${STAGE}.txt"
  grep -q "^PASS:" "$OUTPUT/session-${STAGE}.txt"
done

xcrun simctl ui "$SIM_ID" appearance light
xcrun simctl launch --terminate-running-process "$SIM_ID" edu.neu.lumen --live-activity-checks
for _ in $(seq 1 90); do
  if [[ -f "$CONTAINER/Documents/live-activity-checks.txt" ]]; then break; fi
  sleep 1
done
cp "$CONTAINER/Documents/live-activity-checks.txt" "$OUTPUT/live-activity-checks.txt"
cat "$OUTPUT/live-activity-checks.txt"
grep -q "^PASS:" "$OUTPUT/live-activity-checks.txt"
xcrun simctl launch "$SIM_ID" com.apple.Preferences
sleep 3
xcrun simctl io "$SIM_ID" screenshot "$OUTPUT/native-live-activity.png"
# Switch off the cosmetic 09:41 override for these real SpringBoard captures.
xcrun simctl status_bar "$SIM_ID" clear
# Capture the actual SpringBoard-expanded island, not the app-hosted preview.
for KIND in nextCourse custom electricBalance; do
  ARM="$CONTAINER/Documents/system-island-arm-$KIND.txt"
  rm -f "$ARM" "$CONTAINER/Documents/system-island-background-$KIND.txt" "$CONTAINER/Documents/system-island-ready.txt" "$CONTAINER/Documents/system-island-sent.txt"
  xcrun simctl launch --terminate-running-process "$SIM_ID" edu.neu.lumen "--system-island=$KIND"
  for _ in $(seq 1 120); do
    if [[ -f "$CONTAINER/Documents/system-island-ready.txt" ]]; then break; fi
    sleep 0.25
  done
  grep -q "^READY:" "$CONTAINER/Documents/system-island-ready.txt"
  xcrun simctl launch "$SIM_ID" com.apple.Preferences
  # Record the real composed display before arming the background alert.
  # The independent macOS 26 job decodes full frames and verifies them with Vision.
  python3 "$ROOT/scripts/island_frames.py" capture "$OUTPUT" "$KIND" "$SIM_ID" "$ARM"
  cat "$CONTAINER/Documents/system-island-sent.txt"
  grep -q "^PASS:" "$CONTAINER/Documents/system-island-sent.txt"
  xcrun simctl terminate "$SIM_ID" edu.neu.lumen || true
done
