#!/usr/bin/env python3
"""Generate one simulator-test workflow per runner pool.

Primary is macos-26. Fallbacks step down one pool at a time:
macos-26 -> macos-26-intel -> macos-15 -> macos-15-intel
(macos-14 was retired 2026-11-02; never use it.)
Regenerate after editing the template: python3 scripts/make-workflows.py
"""
import pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
WF = ROOT / ".github" / "workflows"

RUNNERS = [
    ("test-simulator.yml", "macos-26", "Simulator Test"),
    ("test-simulator-fallback-macos-26-intel.yml", "macos-26-intel",
     "Simulator Test (macos-26-intel fallback)"),
    ("test-simulator-fallback-macos-15.yml", "macos-15",
     "Simulator Test (macos-15 fallback)"),
    ("test-simulator-fallback-macos-15-intel.yml", "macos-15-intel",
     "Simulator Test (macos-15-intel fallback)"),
]

TEMPLATE = """name: {name}

on:
  workflow_dispatch:
    inputs:
      target:
        description: "Preset target (custom uses repo/bundle inputs below)"
        type: choice
        options: [sonic, gta, custom]
        default: sonic
      repo:
        description: "Custom repo, e.g. SquirtleDev/GTA-6-iOS"
        type: string
        default: ""
      ref:
        description: "Branch or tag to test"
        type: string
        default: main
      bundle_id:
        description: "Custom bundle ID"
        type: string
        default: ""
      screens:
        description: "Comma list of -SRPScreen names (empty = GTA defaults, all tabs/popups/editor)"
        type: string
        default: ""

jobs:
  sim-test:
    runs-on: {runner}
    timeout-minutes: 45
    steps:
      - uses: actions/checkout@v4

      - name: Resolve target
        id: target
        run: |
          case "${{{{ inputs.target }}}}" in
            sonic)
              echo "repo=SquirtleDev/The-Binding-Of-Sonic---Shattered-Reality" >> "$GITHUB_OUTPUT"
              echo "bundle=com.squirtle.sonicshattered" >> "$GITHUB_OUTPUT"
              ;;
            gta)
              echo "repo=SquirtleDev/GTA-6-iOS" >> "$GITHUB_OUTPUT"
              echo "bundle=com.squirtle.remoteplay" >> "$GITHUB_OUTPUT"
              ;;
            custom)
              echo "repo=${{{{ inputs.repo }}}}" >> "$GITHUB_OUTPUT"
              echo "bundle=${{{{ inputs.bundle_id }}}}" >> "$GITHUB_OUTPUT"
              ;;
          esac

      - name: Run simulator harness
        env:
          OUT_DIR: ${{{{ github.workspace }}}}/test-output
          SCREENS: ${{{{ inputs.screens }}}}
        run: |
          chmod +x scripts/sim-test.sh
          scripts/sim-test.sh \\
            "${{{{ steps.target.outputs.repo }}}}" \\
            "${{{{ inputs.ref }}}}" \\
            "${{{{ steps.target.outputs.bundle }}}}"

      - name: Publish summary
        if: always()
        run: cat test-output/summary.md >> "$GITHUB_STEP_SUMMARY" || true

      - name: Upload screenshots and logs
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: sim-test-output-${{{{ inputs.target }}}}-${{{{ github.run_number }}}}
          path: test-output/
          if-no-files-found: warn
"""

WF.mkdir(parents=True, exist_ok=True)
for filename, runner, name in RUNNERS:
    path = WF / filename
    path.write_text(TEMPLATE.format(name=name, runner=runner))
    print(f"wrote {path.relative_to(ROOT)} (runs-on: {runner})")
