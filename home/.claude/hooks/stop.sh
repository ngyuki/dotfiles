#!/bin/bash

input="$(cat -)"
echo "$input" >> /tmp/claude-stop.log

dir="${CLAUDE_PROJECT_DIR:-$(jq -r '.cwd // empty' <<<"$input")}"
dir=${dir%/}
title=${dir##*/}
message="$(jq -r .last_assistant_message <<<"$input")"
stop_hook_active="$(jq -r .stop_hook_active <<<"$input")"

toast -a "Claude Code" -t "Stop: $title" "$message"
exit 0
