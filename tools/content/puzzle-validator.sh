#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
GODOT_BIN="${GODOT_BIN:-godot}"
CLASS_CACHE="$ROOT/.godot/global_script_class_cache.cfg"

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  printf '%s\n' 'Usage: puzzle-validator.sh [--level 15|17|19] [--max-states N] [--timeout-ms N]'
  exit 0
fi

if [[ ! -s "$CLASS_CACHE" ]]; then
  printf 'ERROR: Godot global script class cache is missing.\n' >&2
  printf '%s\n' 'Phone-only setup:' >&2
  printf '%s\n' '  1. bash tools/content/android-editor-sync.sh export' >&2
  printf '%s\n' '  2. Open the printed project path in Godot Android Editor 4.7.2 and wait for import.' >&2
  printf '%s\n' '  3. Run android-editor-sync.sh import-cache <printed-copy-directory>.' >&2
  exit 2
fi

exec "$GODOT_BIN" --headless --path "$ROOT" --script res://tools/content/puzzle_validator.gd -- "$@"
