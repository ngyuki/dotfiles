#!/bin/bash

input="$(cat -)"
echo "$input" >> /tmp/claude-notification.log

# cwd="$(jq -r .cwd <<<"$input")"
# title=${cwd##*/}
# message="$(jq -r .message <<<"$input")"

# toast -a "Claude Code" -t "Notification: $title" "$message"
exit 0
