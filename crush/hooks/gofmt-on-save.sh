#!/usr/bin/env bash
# PostToolUse hook: run gofmt on .go files after edit tools fire.

set -euo pipefail

fmt=$(command -v gofumpt 2>/dev/null || command -v gofmt 2>/dev/null) || exit 0

f="${CRUSH_TOOL_INPUT_FILE_PATH:-}"
[[ "${f##*.}" == go && -f "$f" ]] || exit 0

if ! err=$("$fmt" -w "$f" 2>&1); then
  jq -n --arg f "$f" --arg e "$err" '{context: ("gofmt failed on " + $f + ": " + $e)}'
fi
