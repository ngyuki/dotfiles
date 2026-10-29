#!/bin/bash

input="$(cat -)"
echo "$input" >> /tmp/claude-permission_request.log

cwd="$(jq -r .cwd <<<"$input")"
title=${cwd##*/}
message="$(jq -r '"\(.tool_name):\n  \(.tool_input | .command // .file_path // .url // .skill // "")"' <<<"$input")"

toast -a "Claude Code" -t "PermissionRequest: $title" "$message"
exit 0
