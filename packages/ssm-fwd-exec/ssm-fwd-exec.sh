#!/usr/bin/env bash
#
# ssm-fwd-exec: AWS SSM Session Manager でポートフォワードを張り、
# そのトンネルを使って手元でコマンドを実行する。コマンドが終わったらトンネルを閉じる。
#
# bash 4.3 以降が必要 (macOS の /bin/bash 3.2 では動かない)。
#

set -o pipefail

PROG=ssm-fwd-exec

# bash 4.2 以前は、バックグラウンドのサブシェルで無視された INT/QUIT を元に戻せず、
# コマンドが Ctrl-C で止まらなくなるので、黙って誤動作させずにエラーにする
if [ "${BASH_VERSINFO[0]}" -lt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -lt 3 ]; }; then
  echo "$PROG: bash 4.3 or later is required (current: $BASH_VERSION)" >&2
  exit 1
fi

usage() {
  cat <<EOF
Usage: $PROG -t <target> -p <remote-port> [-h <remote-host>] [-l <local-port>] [-e <VAR>]... [--] [command [args...]]

Start an AWS SSM port forwarding session and run a local command through it.
The tunnel is closed when the command exits.

Options:
  -t <target>       SSM target (instance ID)  [required]
  -p <remote-port>  Destination port number   [required]
  -h <remote-host>  Destination host. Uses AWS-StartPortForwardingSessionToRemoteHost.
                    If omitted, forwards to the target instance itself.
  -l <local-port>   Local port number. If omitted, a free port is chosen automatically.
  -e <VAR>          Export the local port number as <VAR>. May be repeated.
  --help            Show this help.

If command is omitted, \$SHELL (or bash) is started.
SSM_FWD_HOST=127.0.0.1 and SSM_FWD_PORT=<local-port> are always exported.
The exit status is that of the command.

Environment:
  AWS_PROFILE, AWS_REGION   Passed through to the aws command.
  SSM_FWD_WAIT_TIMEOUT      Seconds to wait for the tunnel (default: 30).
EOF
}

die() {
  echo "$PROG: $*" >&2
  exit 1
}

usage_error() {
  echo "$PROG: $*" >&2
  echo "Try '$PROG --help' for more information." >&2
  exit 2
}

is_port() {
  case "$1" in
    '' | *[!0-9]*) return 1 ;;
  esac
  [ "${#1}" -le 5 ] || return 1
  [ "$((10#$1))" -ge 1 ] && [ "$((10#$1))" -le 65535 ]
}

# 127.0.0.1:<port> に接続できれば使用中とみなす
port_in_use() {
  (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null
}

find_free_port() {
  local i port
  for ((i = 0; i < 100; i++)); do
    # 20000-32767 (12768 個) から選ぶ。
    # エフェメラルポート (Linux の既定は 32768-60999、macOS と Windows は 49152-65535) と重なると、
    # 外向きの接続が送信元に使っているポートを選んでしまい、接続では空きに見えても bind に失敗する
    # (WSL2 のミラーモードでは Windows 側のポートとも重なる)。
    port=$((20000 + RANDOM % 12768))
    if ! port_in_use "$port"; then
      echo "$port"
      return 0
    fi
  done
  return 1
}

# ---------------------------------------------------------------------------
# オプションのパース

target=
remote_port=
remote_host=
local_port=
env_names=()

seen_t=
seen_p=
seen_h=
seen_l=

need_value() {
  # $1: option, $2: number of remaining args (including the option)
  [ "$2" -ge 2 ] || usage_error "option $1 requires a value"
}

check_dup() {
  # $1: option, $2: seen flag
  [ -z "$2" ] || usage_error "option $1 specified more than once"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -t)
      need_value "$1" $#
      check_dup "$1" "$seen_t"
      seen_t=1
      target=$2
      shift 2
      ;;
    -p)
      need_value "$1" $#
      check_dup "$1" "$seen_p"
      seen_p=1
      remote_port=$2
      shift 2
      ;;
    -h)
      need_value "$1" $#
      check_dup "$1" "$seen_h"
      seen_h=1
      remote_host=$2
      shift 2
      ;;
    -l)
      need_value "$1" $#
      check_dup "$1" "$seen_l"
      seen_l=1
      local_port=$2
      shift 2
      ;;
    -e)
      need_value "$1" $#
      env_names+=("$2")
      shift 2
      ;;
    -?*)
      usage_error "unknown option: $1"
      ;;
    *)
      break
      ;;
  esac
done

[ -n "$target" ] || usage_error "option -t is required"
[ -n "$remote_port" ] || usage_error "option -p is required"
is_port "$remote_port" || usage_error "invalid port number for -p: $remote_port"
remote_port=$((10#$remote_port))

if [ -n "$seen_h" ]; then
  case "$remote_host" in
    '' | *[!A-Za-z0-9._:-]*) usage_error "invalid host for -h: $remote_host" ;;
  esac
fi

if [ -n "$seen_l" ]; then
  is_port "$local_port" || usage_error "invalid port number for -l: $local_port"
  local_port=$((10#$local_port))
fi

for name in "${env_names[@]}"; do
  case "$name" in
    '' | [0-9]* | *[!A-Za-z0-9_]*) usage_error "invalid environment variable name for -e: $name" ;;
  esac
done

if [ $# -eq 0 ]; then
  set -- "${SHELL:-bash}"
fi

wait_timeout=${SSM_FWD_WAIT_TIMEOUT:-30}
case "$wait_timeout" in
  '' | *[!0-9]*) die "invalid SSM_FWD_WAIT_TIMEOUT: $wait_timeout" ;;
esac

# ---------------------------------------------------------------------------
# ローカルポートの決定

if [ -n "$local_port" ]; then
  if port_in_use "$local_port"; then
    die "local port $local_port is already in use"
  fi
else
  local_port=$(find_free_port) || die "failed to find a free local port"
fi

# ---------------------------------------------------------------------------
# 後始末

tmpdir=
aws_pid=
cmd_pid=
cleaned=

cleanup() {
  [ -z "$cleaned" ] || return 0
  cleaned=1

  if [ -n "$aws_pid" ]; then
    # aws は専用のプロセスグループで動いているので、グループごと止める
    # (aws -> session-manager-plugin のような孫プロセスも含めて)
    kill -TERM -- "-$aws_pid" 2>/dev/null
    local i
    for ((i = 0; i < 30; i++)); do
      kill -0 -- "-$aws_pid" 2>/dev/null || break
      sleep 0.1
    done
    if kill -0 -- "-$aws_pid" 2>/dev/null; then
      kill -KILL -- "-$aws_pid" 2>/dev/null
    fi
    wait "$aws_pid" 2>/dev/null
  fi

  if [ -n "$tmpdir" ]; then
    rm -f -- "$tmpdir/aws.log"
    rmdir -- "$tmpdir" 2>/dev/null
  fi
}

# shellcheck disable=SC2329 # trap から呼ばれる
on_signal() {
  # $1: signal name, $2: exit status
  if [ -n "$cmd_pid" ]; then
    kill "-$1" "$cmd_pid" 2>/dev/null
    while kill -0 "$cmd_pid" 2>/dev/null; do
      sleep 0.1
    done
    wait "$cmd_pid" 2>/dev/null
  fi
  cleanup
  exit "$2"
}

trap cleanup EXIT
trap 'on_signal INT 130' INT
trap 'on_signal TERM 143' TERM
trap 'on_signal HUP 129' HUP

show_aws_log() {
  if [ -s "$tmpdir/aws.log" ]; then
    cat -- "$tmpdir/aws.log" >&2
  fi
}

# ---------------------------------------------------------------------------
# トンネルの開始

tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/$PROG.XXXXXX") || die "failed to create a temporary directory"

if [ -n "$seen_h" ]; then
  document=AWS-StartPortForwardingSessionToRemoteHost
  parameters="{\"host\":[\"$remote_host\"],\"portNumber\":[\"$remote_port\"],\"localPortNumber\":[\"$local_port\"]}"
  dest_host=$remote_host
else
  document=AWS-StartPortForwardingSession
  parameters="{\"portNumber\":[\"$remote_port\"],\"localPortNumber\":[\"$local_port\"]}"
  dest_host=$target
fi

# set -m の間に起動したバックグラウンドジョブは専用のプロセスグループに入る (pgid = pid)。
# 端末のフォアグラウンドのグループから外れるので、Ctrl-C はトンネルに届かない。
set -m
aws ssm start-session \
  --target "$target" \
  --document-name "$document" \
  --parameters "$parameters" \
  </dev/null >"$tmpdir/aws.log" 2>&1 &
aws_pid=$!
set +m

# ポートが開くのを待つ。
# 実際にポートへ接続して確かめると、転送先 (MySQL など) に空の接続が届いてしまうので、
# session-manager-plugin の出力で判断する。
ticks=$((wait_timeout * 5))
ready=
for ((i = 0; i < ticks; i++)); do
  if grep -q 'Waiting for connections' "$tmpdir/aws.log" 2>/dev/null; then
    ready=1
    break
  fi
  if ! kill -0 "$aws_pid" 2>/dev/null; then
    show_aws_log
    die "failed to start SSM session"
  fi
  sleep 0.2
done

if [ -z "$ready" ]; then
  show_aws_log
  die "timed out waiting for the tunnel to open (${wait_timeout}s)"
fi

echo "$PROG: 127.0.0.1:$local_port -> $dest_host:$remote_port" >&2

# ---------------------------------------------------------------------------
# コマンドの実行

export SSM_FWD_HOST=127.0.0.1
export SSM_FWD_PORT="$local_port"
for name in "${env_names[@]}"; do
  export "$name=$local_port"
done

# 実行中の Ctrl-C は端末のプロセスグループ全体 (このスクリプトとコマンド) に届く。
# 処理はコマンド側に任せ、こちらは何もしない (mysql ならクエリのキャンセルだけが起きる)。
trap ':' INT

# コマンドはバックグラウンドのサブシェルで実行して終了を待つ。
# フォアグラウンドで実行すると、子が終わるまで TERM の trap が実行されないため。
# ジョブ制御なしの非同期コマンドは INT/QUIT が無視され、stdin が /dev/null になるので、
# サブシェルの中で INT/QUIT を元に戻し、退避しておいた stdin を渡す。
exec 3<&0
(
  trap - INT QUIT TERM HUP EXIT
  exec "$@" <&3 3<&-
) &
cmd_pid=$!
exec 3<&-

# コマンドの終了をポーリングで待つ。
# wait "$cmd_pid" はシグナルで中断されると 128 以上を返して戻るが、それを待ち直すと、
# まれに子の終了を取りこぼして別の子 (aws) が終わるまで返らなくなる (bash 5.3 で確認)。
# bash は終了した子を SIGCHLD で回収して終了ステータスを覚えているので、
# 終わったあとの wait は、その終了ステータスをすぐに返す。
while kill -0 "$cmd_pid" 2>/dev/null; do
  sleep 0.1
done
wait "$cmd_pid"
status=$?
cmd_pid=

cleanup
exit "$status"
