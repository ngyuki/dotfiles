#!/usr/bin/env bash
set -euo pipefail

[ "${FENCE_SANDBOX:-}" = 1 ] && exit 0

# jq -n '{
#   continue: false,
#   stopReason: "Plan approved outside fence.\nTo run sandboxed, restart with: fence -- claude --dangerously-skip-permissions --continue\nTo continue without the sandbox, send any prompt (e.g. \"ok\")."
# }'

jq -n '{ continue: true }'
