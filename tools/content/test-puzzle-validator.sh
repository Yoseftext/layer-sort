#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
GODOT_BIN="${GODOT_BIN:-godot}"
CLASS_CACHE="$ROOT/.godot/global_script_class_cache.cfg"

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  printf '%s\n' 'Usage: test-puzzle-validator.sh'
  exit 0
fi

if [[ ! -s "$CLASS_CACHE" ]]; then
  printf 'ERROR: Godot global script class cache is missing.\n' >&2
  printf '%s\n' 'Use the phone-only setup in tools/content/README.md.' >&2
  exit 2
fi

exec "$GODOT_BIN" --headless --path "$ROOT" --script res://tests/g5/puzzle_validator_test.gd
