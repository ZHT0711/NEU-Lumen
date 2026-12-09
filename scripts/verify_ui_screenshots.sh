#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT="$ROOT/build/ui-preview"
LOG="${RUNNER_TEMP}/system-island-tests.log"

# Verify the actual captures with host Vision, which runs separately from the
# simulator toolchain, before the same files are packaged for distribution.
PROFILE="${UI_PREVIEW_PROFILE:-full}"
case "$PROFILE" in
  nightly)
    HEADERS=(academic-center native-analysis)
    SCREENS=(card services native-map campus-journey)
    ;;
  full)
    HEADERS=(academic-center native-analysis native-downloads)
    SCREENS=(services services-directory services-art grades mooc chaoxing
      native-payment native-electricity native-bills native-analysis native-map
      indoor-navigation indoor-route indoor-points native-library native-telephone
      native-vpn native-mail native-news native-agenda native-downloads
      notifications academic-services academic-exams)
    ;;
  *)
    printf 'Unknown UI preview profile: %s\n' "$PROFILE" >&2
    exit 1
    ;;
esac

WORK="$(mktemp -d "${RUNNER_TEMP}/NEU-Lumen-ocr.XXXXXX")"
OCR="$WORK/system-island-check"
cleanup() {
  rm -f "$OCR" "$WORK/island-video"
  rmdir "$WORK"
}
trap cleanup EXIT
swiftc -warnings-as-errors "$ROOT/scripts/check_system_island.swift" -o "$OCR" 2>&1 | tee "$LOG"

for SCREEN in "${HEADERS[@]}"; do
  "$OCR" "$OUTPUT/$SCREEN-light.png" "screen:$SCREEN" 2>&1 \
    | tee "$OUTPUT/service-title-$SCREEN.txt" | tee -a "$LOG"
done
for MODE in light dark; do
  STATE="$OUTPUT/services-panel-$MODE-state.txt"
  CHECKS="$OUTPUT/services-panel-$MODE-checks.txt"
  cat "$STATE" > "$CHECKS"
  if ! grep -Fxq 'PASS: UIKit service indicator opened 12-item collection; index, VoiceOver and visible cells checked' "$STATE"; then
    printf 'Service switcher fixture did not verify its 12-item UIKit collection (%s):\n' "$MODE" >&2
    cat "$STATE" >&2
    exit 1
  fi
  "$OCR" "$OUTPUT/services-art-$MODE.png" screen:services-art 2>&1 \
    | tee -a "$CHECKS" | tee -a "$LOG"
done

AFFAIRS_CHECKS="$OUTPUT/affairs-card-margins.txt"
cat "$OUTPUT/affairs-page-state.txt" > "$AFFAIRS_CHECKS"
for MODE in light dark; do
  "$OCR" "$OUTPUT/native-affairs-$MODE.png" screen:native-affairs 2>&1 \
    | tee -a "$AFFAIRS_CHECKS" | tee -a "$LOG"
done

: > "$OUTPUT/screen-content-checks.txt"
for SCREEN in "${SCREENS[@]}"; do
  "$OCR" "$OUTPUT/$SCREEN-light.png" "screen:$SCREEN" 2>&1 \
    | tee -a "$OUTPUT/screen-content-checks.txt" | tee -a "$LOG"
done
if [[ "$PROFILE" == full ]]; then
  swiftc -swift-version 5 -warnings-as-errors -parse-as-library -target "$(uname -m)-apple-macos13.0" \
    "$ROOT/scripts/island_video.swift" -o "$WORK/island-video" 2>&1 | tee -a "$LOG"
  : > "$OUTPUT/system-island-checks.txt"
  for KIND in nextCourse custom electricBalance; do
    python3 "$ROOT/scripts/island_frames.py" select "$OUTPUT" "$KIND" "$OCR" "$WORK/island-video"
    # Recheck the canonical unaltered PNG independently before packaging.
    "$OCR" "$OUTPUT/system-island-$KIND.png" "$KIND" 2>&1 \
      | tee -a "$OUTPUT/system-island-checks.txt" | tee -a "$LOG"
  done
fi

: > "$OUTPUT/haptics-content-checks.txt"
for CAPTURE in haptics-about-light haptics-about-dark haptics-ocean-light haptics-dial-light haptics-dial-ax-light; do
  case "$CAPTURE" in
    haptics-about-*) HAPTIC_KIND=haptics-about ;;
    haptics-ocean-*) HAPTIC_KIND=haptics-ocean ;;
    haptics-dial-*) HAPTIC_KIND=haptics-dial ;;
  esac
  "$OCR" "$OUTPUT/$CAPTURE.png" "screen:$HAPTIC_KIND" 2>&1 \
    | tee -a "$OUTPUT/haptics-content-checks.txt" | tee -a "$LOG"
  # This filename-bound PASS is emitted only after the real Vision pipeline succeeds.
  printf 'PASS: haptics capture %s.png\n' "$CAPTURE" \
    | tee -a "$OUTPUT/haptics-content-checks.txt" | tee -a "$LOG"
done
python3 "$ROOT/scripts/package_ui_preview.py" "$OUTPUT"
