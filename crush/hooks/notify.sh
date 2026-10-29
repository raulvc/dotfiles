#!/usr/bin/env bash
# TurnEnd / StopFailure hook: desktop notification when a turn ends or fails.

set -euo pipefail

msg=$(jq -r 'if .error then "Turn failed: \(.error)"
  else ((.last_assistant_message // "Turn finished") | gsub("\n";" ") | .[0:120]) end')

notify-send -a Crush "Crush" "$msg" & disown
