#!/usr/bin/env bash
# IPA Test Lab — simulator harness.
# Clones a target iOS app repo, builds it for the iOS Simulator from source,
# boots a simulator, installs + launches the app, captures screenshots and
# logs, and writes a summary. A signed device IPA cannot run in the
# simulator (wrong CPU slice + signing), so source builds are the test path.
#
# Usage:
#   sim-test.sh <repo> <ref> <bundle-id> [scheme]
#   sim-test.sh SquirtleDev/GTA-6-iOS main com.squirtle.remoteplay
set -uo pipefail

REPO="${1:?repo required, e.g. SquirtleDev/GTA-6-iOS}"
REF="${2:-main}"
BUNDLE_ID="${3:?bundle id required}"
SCHEME="${4:-}"

OUT="${OUT_DIR:-$PWD/test-output}"
WORK="$(mktemp -d)"
mkdir -p "$OUT/screenshots"
SUMMARY="$OUT/summary.md"
: > "$SUMMARY"
log() { echo "[sim-test] $*" | tee -a "$OUT/harness.log"; }
note() { echo "$*" >> "$SUMMARY"; }

note "# Simulator test: $REPO @ $REF"
note ""
note "- Bundle ID: \`$BUNDLE_ID\`"
note "- Runner: \`$(uname -m)\` / $(sw_vers -productVersion 2>/dev/null || echo unknown)"
note "- Xcode: $(xcodebuild -version 2>/dev/null | head -1 || echo unknown)"

fail() { note ""; note "**FAILED:** $1"; log "FAILED: $1"; exit 1; }

# --- Clone target -----------------------------------------------------------
log "Cloning $REPO @ $REF"
git clone --depth 1 --branch "$REF" "https://github.com/$REPO.git" "$WORK/src" \
  >>"$OUT/harness.log" 2>&1 || fail "clone failed"
cd "$WORK/src" || fail "cd failed"
note "- Commit: \`$(git rev-parse --short HEAD)\`"

# GTA-6-iOS style repos store binary assets base64-encoded; decode if present.
if [ -f scripts/decode-assets.py ]; then
  log "Decoding base64 assets"
  python3 scripts/decode-assets.py >>"$OUT/harness.log" 2>&1 || fail "decode-assets failed"
fi

# --- Generate project if XcodeGen spec present ------------------------------
if [ -f project.yml ]; then
  if ! command -v xcodegen >/dev/null; then
    log "Installing XcodeGen"
    brew install xcodegen >>"$OUT/harness.log" 2>&1 || fail "xcodegen install failed"
  fi
  xcodegen generate >>"$OUT/harness.log" 2>&1 || fail "xcodegen generate failed"
fi

PROJECT="$(ls -d *.xcodeproj 2>/dev/null | head -1)"
[ -n "$PROJECT" ] || fail "no .xcodeproj found after generate"
if [ -z "$SCHEME" ]; then
  SCHEME="$(xcodebuild -list -project "$PROJECT" 2>/dev/null \
    | awk '/Schemes:/{flag=1;next} flag && NF {print $1; exit}')"
fi
[ -n "$SCHEME" ] || fail "could not determine scheme"
note "- Project: \`$PROJECT\`  Scheme: \`$SCHEME\`"

# --- Pick + boot a simulator -------------------------------------------------
SIM_UDID="$(xcrun simctl list devices available \
  | grep -E 'iPhone' | grep -v unavailable | head -1 \
  | sed -E 's/.*\(([0-9A-Fa-f-]{36})\).*/\1/')"
[ -n "$SIM_UDID" ] || fail "no available iPhone simulator"
SIM_NAME="$(xcrun simctl list devices | grep "$SIM_UDID" | sed -E 's/^ *//;s/ \(.*//')"
note "- Simulator: $SIM_NAME (\`$SIM_UDID\`)"
log "Booting $SIM_NAME"
xcrun simctl boot "$SIM_UDID" 2>/dev/null || true
xcrun simctl bootstatus "$SIM_UDID" -b >>"$OUT/harness.log" 2>&1 || fail "simulator boot failed"

# --- Build for simulator ------------------------------------------------------
log "Building $SCHEME for simulator"
xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
  -destination "id=$SIM_UDID" -configuration Debug \
  -derivedDataPath "$WORK/DerivedData" \
  CODE_SIGNING_ALLOWED=NO build >"$OUT/build.log" 2>&1
BUILD_RC=$?
tail -5 "$OUT/build.log"
[ $BUILD_RC -eq 0 ] || fail "xcodebuild failed (see build.log artifact)"
note "- Build: **succeeded**"

APP_PATH="$(find "$WORK/DerivedData/Build/Products" -maxdepth 2 -name '*.app' | head -1)"
[ -n "$APP_PATH" ] || fail "built .app not found"
note "- App: \`$(basename "$APP_PATH")\`"

# --- Install + launch ---------------------------------------------------------
log "Installing"
xcrun simctl install "$SIM_UDID" "$APP_PATH" >>"$OUT/harness.log" 2>&1 \
  || fail "simctl install failed"

# Capture unified log for the app process in the background.
xcrun simctl spawn "$SIM_UDID" log stream --style compact \
  --predicate "processImagePath CONTAINS \"$(basename "$APP_PATH" .app)\"" \
  >"$OUT/app.log" 2>&1 &
LOG_PID=$!

log "Launching $BUNDLE_ID"
LAUNCH_OUT="$(xcrun simctl launch "$SIM_UDID" "$BUNDLE_ID" 2>&1)"
echo "$LAUNCH_OUT" >>"$OUT/harness.log"
APP_PID="$(echo "$LAUNCH_OUT" | sed -E 's/.*: ([0-9]+).*/\1/')"
[ -n "$APP_PID" ] && [ "$APP_PID" != "$LAUNCH_OUT" ] || fail "launch failed: $LAUNCH_OUT"
note "- Launch: **ok** (pid $APP_PID)"

# Screenshot with a hard timeout: simctl io can hang on a headless
# simulator (observed 2026-12-23: harness stalled after launch, no shots).
shot() {
  local dest="$1"
  xcrun simctl io "$SIM_UDID" screenshot "$dest" >>"$OUT/harness.log" 2>&1 &
  local pid=$! waited=0
  while kill -0 "$pid" 2>/dev/null; do
    sleep 1; waited=$((waited + 1))
    if [ "$waited" -ge 12 ]; then
      kill -9 "$pid" 2>/dev/null || true
      log "screenshot TIMED OUT: $dest"
      return 1
    fi
  done
  wait "$pid" 2>/dev/null
}

# --- Screenshots over time -----------------------------------------------------
PREV=0
for t in 2 5 10; do
  sleep $((t - PREV)); PREV=$t
  shot "$OUT/screenshots/shot-${t}s.png" && log "screenshot ${t}s captured"
done

# --- Crash / liveness check -----------------------------------------------------
if xcrun simctl spawn "$SIM_UDID" launchctl list 2>/dev/null | grep -q "$BUNDLE_ID"; then
  note "- Alive after 10s: **yes**"
else
  note "- Alive after 10s: **NO — crashed or exited (check app.log)**"
fi

# --- Per-screen screenshots ---------------------------------------------------
# SCREENS env: comma list of screen names passed to the app as
# `-SRPScreen <name>` launch argument (GTA preview-seed screens).
# GTA defaults to every tab/popup/editor/scheme so screenshots can be
# compared 1:1 against the approved previews.
if [ -z "${SCREENS:-}" ] && [ "$BUNDLE_ID" = "com.squirtle.remoteplay" ]; then
  SCREENS="guest,video,controller,audio,controls,host,pairing,join-code,guest-request,session-ended,times-up,watch,touch-editor,touch-editor-xbox,scheme,scheme-xbox,scheme-kbm"
fi
if [ -n "${SCREENS:-}" ]; then
  note "- Screens: \`$SCREENS\`"
  IFS=',' read -ra SCREEN_LIST <<< "$SCREENS"
  for screen in "${SCREEN_LIST[@]}"; do
    xcrun simctl terminate "$SIM_UDID" "$BUNDLE_ID" 2>/dev/null || true
    sleep 1
    if xcrun simctl launch "$SIM_UDID" "$BUNDLE_ID" -SRPScreen "$screen" >>"$OUT/harness.log" 2>&1; then
      sleep 3
      shot "$OUT/screenshots/screen-${screen}.png" && log "screen $screen captured" \
        || note "- Screen $screen: screenshot FAILED"
    else
      note "- Screen $screen: launch FAILED"
    fi
  done
fi

kill $LOG_PID 2>/dev/null || true
xcrun simctl terminate "$SIM_UDID" "$BUNDLE_ID" 2>/dev/null || true

note ""
note "Screenshots and logs are in the run artifacts (\`sim-test-output\`)."
log "Done. Summary:"
cat "$SUMMARY"
