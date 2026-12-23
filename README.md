# IPA Test Lab

Simulator test harness for SquirtleDev iOS apps. Muse tests builds here
**before** they ship — screenshots and logs from a real iOS Simulator on a
GitHub Mac runner, instead of guessing from a green compile.

## Why source builds, not IPAs

A signed device IPA cannot run in the simulator: it's an arm64 device slice
with device signing. The lab clones the app repo, builds the same source for
the simulator, installs it, launches it, and captures what it actually does.
Device-only behavior (real GPU, haptics, Bluetooth, signing) still needs the
user's iPhone — simulator-green is not device-verified.

## How to run

Actions → **Simulator Test** → Run workflow → pick a target:

- `sonic` — SquirtleDev/The-Binding-Of-Sonic---Shattered-Reality
  (`com.squirtle.sonicshattered`)
- `gta` — SquirtleDev/GTA-6-iOS (`com.squirtle.remoteplay`)
- `custom` — any public repo with an XcodeGen `project.yml` or `.xcodeproj`;
  fill in repo + bundle ID inputs

Optional `ref` input tests a branch/tag instead of `main`.

Each run uploads a `sim-test-output-*` artifact: screenshots at 2s/5s/10s
after launch, `build.log`, `app.log` (unified log for the app process),
`harness.log`, and `summary.md` (also posted to the run summary page).
The harness fails the run if clone, asset decode, project generation, build,
install, or launch fails, and reports if the app died within 10 seconds.

## Runner fallback chain

Always try **macos-26** first (`test-simulator.yml`). If it queue-cancels or
fails twice for the same commit, step down one pool at a time, each with its
own dispatch-only workflow:

1. `test-simulator.yml` — macos-26
2. `test-simulator-fallback-macos-26-intel.yml` — macos-26-intel
3. `test-simulator-fallback-macos-15.yml` — macos-15
4. `test-simulator-fallback-macos-15-intel.yml` — macos-15-intel

`macos-14` was retired 2026-11-02 — never use it. Keep checking macos-26 for
new commits; fallbacks are for queue trouble, not a permanent move.

## Layout

- `scripts/sim-test.sh` — the harness (clone → decode assets → XcodeGen →
  build → boot sim → install → launch → screenshots/logs → summary)
- `scripts/make-workflows.py` — regenerates the four workflows from one
  template so they never drift: `python3 scripts/make-workflows.py`

Repos that store binary assets base64-encoded under `AssetsEncoded/` with a
`scripts/decode-assets.py` (like GTA-6-iOS) are handled automatically.
