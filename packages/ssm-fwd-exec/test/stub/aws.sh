#!/usr/bin/env bash
#
# テスト用の aws コマンドのスタブ。
# `aws ssm start-session ... --parameters '{..."localPortNumber":["N"]}'` を受け取り、
# 子プロセス (session-manager-plugin 役) で 127.0.0.1:N を listen する。
#
# 環境変数:
#   STUB_STATE_DIR  引数 (args) と pid (pids) を記録するディレクトリ (必須)
#   STUB_MODE       normal (既定) / fail / delay / never / ignore-term
#   STUB_RESPONSE   接続されたときに返す文字列 (既定: hello)
#

set -u

state=${STUB_STATE_DIR:?STUB_STATE_DIR is required}
mode=${STUB_MODE:-normal}

printf '%s\n' "$@" >"$state/args"
echo "$$" >>"$state/pids"

# 本物の aws も SIGINT を無視して子 (plugin) に任せる
trap '' INT

params=
while [ $# -gt 0 ]; do
  case "$1" in
    --parameters)
      params=$2
      shift 2
      ;;
    *) shift ;;
  esac
done

lport=$(printf '%s' "$params" | sed -n 's/.*"localPortNumber":\["\([0-9]*\)"\].*/\1/p')

if [ "$mode" = fail ]; then
  echo "An error occurred (TargetNotConnected) when calling the StartSession operation: stub failure" >&2
  exit 254
fi

echo "Starting session with SessionId: stub-0123456789"

if [ "$mode" = delay ]; then
  sleep 1
fi

if [ "$mode" = never ]; then
  # listen しないまま居座る
  sleep 300 &
  echo "$!" >>"$state/pids"
  wait
  exit 0
fi

# session-manager-plugin 役の子プロセス
(
  listen=("TCP-LISTEN:$lport,bind=127.0.0.1,reuseaddr,fork" "SYSTEM:echo ${STUB_RESPONSE:-hello}")
  if [ "$mode" = ignore-term ]; then
    # socat は自分で TERM を処理して終了するので、TERM を無視するシェルを残す
    trap '' TERM
    socat "${listen[@]}" &
    while :; do sleep 0.1; done
  fi
  exec socat "${listen[@]}"
) &
plugin_pid=$!
echo "$plugin_pid" >>"$state/pids"

# listen が始まるまで待ってから本物と同じメッセージを出す
listening=
for _ in $(seq 1 50); do
  if (exec 3<>"/dev/tcp/127.0.0.1/$lport") 2>/dev/null; then
    listening=1
    break
  fi
  sleep 0.1
done
if [ -z "$listening" ]; then
  echo "stub: failed to listen on $lport" >&2
  kill "$plugin_pid" 2>/dev/null
  exit 1
fi

echo "Port $lport opened for sessionId stub-0123456789."
echo "Waiting for connections..."

if [ "$mode" = ignore-term ]; then
  trap '' TERM
fi

wait "$plugin_pid"
