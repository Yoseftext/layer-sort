---
name: android-godot-qa
description: Use for authoritative Android builds, APK provenance, and bounded Layer Sort physical-device QA through the package-scoped agentctl wrapper.
---

# Android Build and Device QA

## Authoritative build

Inspect `ENGINE_VERSION.lock` and the active GitHub Actions workflow before building.

The checked-in G3-B/G5 workflow uses:
- GitHub Actions `ubuntu-24.04`
- Pinned Godot 4.7.2 Standard Linux `x86_64` archive and matching export templates
- JDK 17.0.21+9
- Android compile SDK 36 and Build Tools 36.1.0
- Android ARM64 output

The local Debian PRoot is ARM64 with Godot 4.7.2, Java 21.0.13, and a different Android SDK package set. Local export is supplemental only. Do not install SDK 36 to imitate CI.

## Device identity and single entrypoint

The verified target is OPPO CPH1937 / product OP4B80L1 / Android 11 / API 30. The only approved game package is:

`com.yoseftext.layersort.dev`

Use only `tools/device-tests/agentctl`. It uses the existing ADB server at `127.0.0.1:5037` and the shared lock `/root/device-tests/test.lock`. It does not start/restart ADB, connect/disconnect devices, start Appium, or create a replacement lock.

Supported commands:
- `fetch-build --run-id <ID> --commit <40-hex-SHA>` downloads and verifies the
  exact successful push/manual-dispatch GitHub Actions debug build. It stores
  the APK and provenance under `.runtime/device-qa/artifacts/`; it does not
  access the phone or install the APK. Older build artifacts without a
  provenance manifest are rejected. Use a fresh run for the exact commit.
- `status`, `resources`, `battery`, `thermal`
- `classic-plan TUBES` plans a previously observed Classic capacity-4 board offline. Example: `classic-plan 0111_100_0`, digits are color IDs from bottom to top, `_` separates tubes and `x` is empty. The output is a plan only: it does not observe the board, touch the device, or verify any move.
- `screenshot` only when Layer Sort is verified in the foreground
- `logcat` filtered to the Layer Sort process PID and selected markers
- `inspect-installed` reads the fixed debug package state and, when installed, verifies its APK identity

The wrapper also contains `install-build`, `launch`, `stop`, `tap`, and `swipe`.
Do not assume those operations are agent-accessible: the active Hook and session
grant determine the allowed operations. A prepared play-session may expose
`game-open`, `game-capture`, `game-tap`, `game-move`, `game-classic`, and `game-finish` for the
verified build. A capture-restore session is separately scoped. Device mutations
must stay within the owner's delegated purpose and active grant, with the shared
lock, foreground and identity checks. A flag or approval label is audit metadata,
not proof of authority. Never claim an install or device test from mock results.

The wrapper does not expose arbitrary shell, arbitrary ADB arguments, package
selection, uninstall, clear-data, permission changes, global settings, or
service management. The device specialist may use wrapper commands only if its
native tool and active policy actually permit them; otherwise report the limit.

## Bounded local Classic run

In an active play-session only, `game-classic BOARD TUBE_X SLOT_Y OFFSET LIMIT`
executes at most LIMIT (1–5) solver moves without invoking a model between them.
The owner or agent must first observe the current supported Classic board and
calibrate exact native-pixel tube centers and layer sample rows (bottom to top).
`BOARD` uses the same format as `classic-plan`; `TUBE_X` and `SLOT_Y` are
underscore-separated pixel coordinates, OFFSET is the horizontal sample offset
from each tube center (0–32 pixels). Example from one 720x1600 layout only:
`game-classic 0111_100_0 232_360_488 935_851_768_684 14 2`. Never assume this
example matches another screen. The runner samples PNG pixels locally and stops
on uncertain colors, state changes, loss of focus, or failed input. An UNKNOWN
checkpoint after input blocks further play in that session. A PASS with
`plan_complete: false` verifies only the completed moves, not a level victory;
a win overlay or other layout change can make the final checkpoint UNKNOWN.
Pillow is required in `/usr/bin/python3`; if unavailable the command reports
UNKNOWN before play. This is not visual or touchscreen accuracy validation.

## Coordinates and gameplay evidence

- Use the native screenshot width and height and the actual visible tube centers for device input. A resized image preview may use different coordinates: convert back to native pixels before tapping. Verify the current layout; do not carry fixed tube positions between different boards, builds, screen sizes or orientations.
- After an intended move, verify the board or move counter actually changed before reporting a successful move. Identical before/after screenshots show no observable change; do not report dispatch latency as the time for a successful move. Investigate the selected coordinates and state rather than repeating an uncertain action automatically.
- `DEVICE_LOCAL_CACHE_HIT` refers to cached local regression checks, not to a device screenshot or a simulated device. Attribute screenshots according to their actual capture source and recorded evidence.

## Input semantics and thermal readings

- ADB `input tap/swipe` is synthetic input. It measures in-game hit-testing only; it does not measure finger/touchscreen accuracy.
- Input is rejected unless the exact game package is foreground and coordinates are inside the current display bounds.
- ADB timeouts and unavailable thermal data produce `UNKNOWN`, never an invented `FAIL` or `PASS`.
- Android thermal status 3 or higher is not ready for performance baseline. Re-measure only after the device has rested.
- Performance claims must use Godot runtime monitors plus supported Android battery/thermal diagnostics. Do not infer FPS or CPU temperature from unavailable `dumpsys` fields.

## Appium and other device tools

Appium, UiAutomator2 and an isolated Python client have been observed in this
environment, but installed or running does not prove a current test works.
The owner has authorized useful free tools within project scope. Use existing
Hook-approved session operations; direct Appium is not an approved agent path
unless an appropriately reviewed and granted adapter exposes it. Before adopting
one, verify the exact build, device, focus, session lifecycle and measurable
benefit, and preserve UNKNOWN outcomes. Do not start or alter a global service
as a routine workaround to a missing agent capability.

## Evidence

Use test IDs and report fields from `docs/current/05-QA-TEST-CATALOG.md`.

A valid report distinguishes CI, local supplemental tests, physical-device QA, and owner-reported QA. Use `PASS`, `FAIL`, `SKIP`, `UNVERIFIED`, and `UNKNOWN` where the wrapper explicitly returns UNKNOWN. Preserve failed attempts and evidence; a later pass does not erase a prior failure.
