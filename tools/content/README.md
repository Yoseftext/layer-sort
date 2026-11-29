# Circuit Puzzle Validator

Bounded breadth-first search over the production Circuit rules. The solver calls `LevelLoader`, `MoveRules.pour`, and `WinRules.is_won`; it does not reimplement move or latch behavior.

## Runtime diagnosis

The project is pinned to Godot 4.7.2 Standard / GDScript.

- The Linux ARM64 Godot CLI `4.7.2.stable.official.ed1daf0bf` runs headless scripts successfully after the native Android Editor generates the real global class cache.
- **Verified 2026-11-09:** Godot Android Editor generated `.godot/global_script_class_cache.cfg` in the shared-storage project. `android-editor-sync.sh import-cache` copied 6,813 bytes into the PRoot project; source and destination SHA-256 matched (`0b735cfe3877bc7db0ccdbf02578af204f78448efca08d95b2b8cc6cef0d7af7`).
- **Runtime verification PASS:** `test-puzzle-validator.sh` completed 27 checks with 0 failures. `puzzle-validator.sh` returned top-level `PASS` / exit code 0; levels 15/17/19 returned minimum moves 3/11/14.
- Headless Editor import still crashes with signal 11 while regenerating the editor help cache. `--frame-delay 800` does not resolve it; the native Android Editor route bypasses this host-side crash.
- `/dev/input` exists in the Android PRoot view but metadata access returns `Permission denied`. This is an observed restriction, **not a proven sole cause** of the Godot crash.
- Do not hand-author the generated class cache. Do not change game rules to work around an Editor/host crash.

## Phone-only setup (no PC)

Use the native **Godot Android Editor 4.7.2** to generate the real class cache. This project uses GDScript; it does not need C#/Mono.

The connected OPPO environment reports Android 11, Qualcomm SDM665, and about 8 GB RAM. Godot 4.7's Android editor minimum is Android 7 / 3 GB RAM / OpenGL ES 3.0 for the Compatibility renderer. The device meets those reported baseline requirements. The Android editor remains experimental and its phone UI is not optimized for touch.

**Verified phone export (2026-11-09):** `/sdcard/Download/LayerSortAndroidEditor/20261109T123326Z` contains 521 files (18 MB). `project.godot`, the transfer marker, `circuit_solver.gd`, and `puzzle_validator.gd` were verified. Use this copy. The earlier `20261109T122906Z` export is incomplete and must not be opened. The root-level untracked terminal-help artifact `t --left-right --count \\` is excluded from exports and has not been deleted.

1. Godot Android Editor is already installed on the owner phone. The launcher screenshot confirms it opens and shows `v4.7.2.stable.custom_build [ed1daf0bf]`. Do not install another Godot APK for this task; the required editor is present.
2. The current project picker was observed at `/storage/emulated/0/Documents`. Typing a full `/sdcard/.../project.godot` into the path field did not navigate; the visible folder list remained in Documents. Use the canonical Android path below and enter the **directory only**, not the file name:

   `/storage/emulated/0/Download/LayerSortAndroidEditor/20261109T123326Z`

   Easiest UI route: tap the Up arrow beside the path field once (from Documents to `/storage/emulated/0`), open `Download` → `LayerSortAndroidEditor` → `20261109T123326Z`, then double-tap `project.godot` and choose Import. Alternatively paste the directory path above into the path field and press Enter/Go, then select `project.godot` from the file list.

   If `Download` or the exported folder is absent/inaccessible, check Android Settings → Apps → Special app access → All files access → Godot Engine 4 (release). Godot's official Android Editor documentation states this permission enables project creation, import, and reading from arbitrary device locations. Grant it to Godot Editor only if needed. Do not grant camera or microphone permissions for this workflow.
3. The verified export already exists at the path above; do not export it again unless the source project changes. For a future fresh export, run from Debian PRoot:

   ```sh
   bash tools/content/android-editor-sync.sh export --dry-run
   bash tools/content/android-editor-sync.sh export
   ```

4. Open the exported project directory in Godot Android Editor using the navigation steps above. Double-tap `project.godot` and choose Import. Wait until the project import/scan finishes. The expected generated file is `.godot/global_script_class_cache.cfg` inside the shared-storage project copy.
5. Back in Debian PRoot, import only the generated cache:

   ```sh
   bash tools/content/android-editor-sync.sh import-cache /sdcard/Download/LayerSortAndroidEditor/<printed-folder> --dry-run
   bash tools/content/android-editor-sync.sh import-cache /sdcard/Download/LayerSortAndroidEditor/<printed-folder>
   ```

6. Run the actual Godot CLI tests in PRoot:

   ```sh
   bash tools/content/test-puzzle-validator.sh
   bash tools/content/puzzle-validator.sh
   ```

The helper never deletes files. Export refuses to overwrite an existing destination. Cache import backs up a different existing cache under `.runtime/godot-cache-backups/` before replacement. If shared storage is unavailable, run `termux-setup-storage` in the Termux host shell (not inside Debian), then reopen Debian.

Shizuku is **not required** for this route. Its `rish` terminal bridge is not installed in this PRoot and would provide the Android `shell` identity, not root. It also would not automatically expose Termux's private PRoot project path to another Android app.

## Run

From the repository root, after the Android Editor has generated and the helper has imported the class cache:

```sh
bash tools/content/puzzle-validator.sh
bash tools/content/puzzle-validator.sh --level 15 --level 17 --level 19
bash tools/content/puzzle-validator.sh --timeout-ms 0
bash tools/content/puzzle-validator.sh --max-states 300000 --timeout-ms 5000
bash tools/content/test-puzzle-validator.sh
```

Supported Circuit levels are 15, 17, and 19. The tests replay their fixed authored solutions from `tests/campaign/solutions.json` against the production transition rules and require the solver's minimum move count to match those proofs.

## Result contract

The CLI prints one JSON object. Each level reports:

- `SOLVABLE` with minimum moves and state counts.
- `UNSOLVABLE` only after the finite state space is exhausted.
- `UNKNOWN` when the time or state budget is reached.

Top-level status is `PASS`, `FAIL`, or `UNKNOWN`. Exit codes are supplementary; consumers must inspect the JSON status. A timeout or exhausted state budget must never be reported as `UNSOLVABLE`.

The tests include a strict-parser-valid Circuit fixture whose target colour is trapped inside the closed gate, a zero-millisecond timeout, and a one-state budget. Both resource limits must return `UNKNOWN`, never `UNSOLVABLE`.

No new runtime libraries are required.
