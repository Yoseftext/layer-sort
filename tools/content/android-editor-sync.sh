#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BASE="/sdcard/Download/LayerSortAndroidEditor"
stage=""

usage() {
  cat <<'USAGE'
Phone-only Godot Android Editor bridge

Export a clean project copy to shared storage:
  bash tools/content/android-editor-sync.sh export [--dest /sdcard/Download/LayerSortAndroidEditor/<name>] [--dry-run]

Import the generated global class cache after opening/importing that copy
in Godot Android Editor 4.7.2:
  bash tools/content/android-editor-sync.sh import-cache <copy-directory> [--dry-run]

Export never overwrites an existing folder. On failure it removes only its own
uniquely named temporary staging folder; it never deletes project source files.
USAGE
}

fail() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 2
}

cleanup_stage() {
  if [[ -n "$stage" && -d "$stage" ]]; then
    rm -rf -- "$stage"
  fi
}

mode="${1:-}"
[[ -n "$mode" ]] || { usage; exit 2; }
shift

case "$mode" in
  --help|-h|help)
    usage
    exit 0
    ;;

  export)
    dest=""
    dry_run=false
    while (($#)); do
      case "$1" in
        --dest)
          shift
          (($#)) || fail "Missing value after --dest."
          dest="$1"
          ;;
        --dry-run)
          dry_run=true
          ;;
        --help|-h)
          usage
          exit 0
          ;;
        *)
          fail "Unknown export option: $1"
          ;;
      esac
      shift
    done

    if [[ -z "$dest" ]]; then
      stamp="$(date -u +%Y%m%dT%H%M%SZ)"
      dest="$BASE/$stamp"
    fi

    case "$dest" in
      "$BASE"/*) ;;
      *) fail "Destination must be below $BASE." ;;
    esac

    [[ -d /sdcard/Download ]] || fail "Shared storage is not mounted. Run termux-setup-storage in the Termux host shell, then reopen Debian."
    [[ -w /sdcard/Download ]] || fail "Termux cannot write to shared storage. Grant Termux storage access, then retry."
    [[ ! -e "$dest" ]] || fail "Destination already exists; choose a new --dest path."

    printf 'SOURCE=%s\n' "$ROOT"
    printf 'DESTINATION=%s\n' "$dest"
    printf 'EXCLUDES=.git,.godot,.runtime,.agents,.worktrees,terminal-artifact-file\n'
    if [[ "$dry_run" == true ]]; then
      printf 'DRY_RUN=true; no files written.\n'
      exit 0
    fi

    mkdir -p "$BASE"
    stage="$BASE/.$(basename "$dest").partial.$$"
    [[ ! -e "$stage" ]] || fail "Temporary staging path already exists."
    mkdir "$stage"
    trap cleanup_stage EXIT

    tar -C "$ROOT" \
      --exclude=.git \
      --exclude=.godot \
      --exclude=.runtime \
      --exclude=.agents \
      --exclude=.worktrees \
      --exclude='t --left-right --count *' \
      -cf - . | tar -C "$stage" -xf -

    [[ -s "$stage/project.godot" ]] || fail "Export did not produce project.godot."
    [[ -d "$stage/content" && -d "$stage/scripts" ]] || fail "Export is missing required game directories."
    [[ -s "$stage/tools/content/circuit_solver.gd" ]] || fail "Export is missing the Circuit solver."
    [[ -s "$stage/tools/content/puzzle_validator.gd" ]] || fail "Export is missing the puzzle validator."
    [[ -s "$stage/.gitignore" ]] || fail "Export is missing .gitignore."

    {
      printf 'project=layer-sort\n'
      printf 'expected_godot_version=4.7.2\n'
      printf 'source_commit=%s\n' "$(git -C "$ROOT" rev-parse HEAD)"
      printf 'working_tree_snapshot=true\n'
    } > "$stage/.android-editor-transfer"

    mv "$stage" "$dest"
    stage=""
    trap - EXIT

    printf 'EXPORT_OK=true\n'
    printf 'EXPORTED_FILES=%s\n' "$(find "$dest" -type f | wc -l)"
    printf 'EXPORTED_SIZE=%s\n' "$(du -sh "$dest" | cut -f1)"
    android_dest="${dest/#\/sdcard/\/storage\/emulated\/0}"
    printf 'OPEN_PROJECT_DIRECTORY=%s\n' "$android_dest"
    printf 'OPEN_PROJECT_FILE=%s/project.godot\n' "$android_dest"
    printf 'AFTER_IMPORT_RUN= bash tools/content/android-editor-sync.sh import-cache %q\n' "$dest"
    ;;

  import-cache)
    copy_dir="${1:-}"
    [[ -n "$copy_dir" ]] || fail "Provide the exported project-copy directory."
    shift
    dry_run=false
    while (($#)); do
      case "$1" in
        --dry-run) dry_run=true ;;
        --help|-h) usage; exit 0 ;;
        *) fail "Unknown import-cache option: $1" ;;
      esac
      shift
    done

    [[ -f "$copy_dir/project.godot" ]] || fail "project.godot is missing from the supplied copy."
    marker="$copy_dir/.android-editor-transfer"
    [[ -s "$marker" ]] || fail "Transfer marker is missing; use a fresh export from this repository."
    grep -Fxq 'project=layer-sort' "$marker" || fail "Transfer marker belongs to a different project."
    grep -Fxq 'expected_godot_version=4.7.2' "$marker" || fail "Transfer marker has an unexpected engine pin."

    cache="$copy_dir/.godot/global_script_class_cache.cfg"
    [[ -s "$cache" ]] || fail "Godot has not generated .godot/global_script_class_cache.cfg yet. Open the copy in Godot Android Editor 4.7.2 and wait for import to finish."

    for class_name in TubeModel GameState CircuitRules MoveRules WinRules LevelLoader; do
      grep -Fq "$class_name" "$cache" || fail "Generated class cache does not contain $class_name."
    done

    target="$ROOT/.godot/global_script_class_cache.cfg"
    printf 'SOURCE_CACHE=%s\n' "$cache"
    printf 'TARGET_CACHE=%s\n' "$target"
    if [[ "$dry_run" == true ]]; then
      printf 'DRY_RUN=true; no files written.\n'
      exit 0
    fi

    mkdir -p "$ROOT/.godot"
    if [[ -s "$target" ]] && ! cmp -s "$target" "$cache"; then
      backup_dir="$ROOT/.runtime/godot-cache-backups"
      mkdir -p "$backup_dir"
      cp "$target" "$backup_dir/global_script_class_cache.$(date -u +%Y%m%dT%H%M%SZ).cfg"
    fi

    temp="$target.tmp.$$"
    cp "$cache" "$temp"
    cmp -s "$cache" "$temp" || fail "Cache copy verification failed."
    mv "$temp" "$target"

    printf 'CACHE_IMPORT_OK=true\n'
    printf 'CACHE_BYTES=%s\n' "$(wc -c < "$target")"
    ;;

  *)
    usage
    exit 2
    ;;
esac
