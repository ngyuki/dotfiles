#!/usr/bin/env bats
#
# aws をスタブ (test/stub/aws.sh) に差し替えた結合テスト
#

bats_require_minimum_version 1.5.0

setup() {
  command -v socat >/dev/null || skip "socat is not installed"

  CMD="$BATS_TEST_DIRNAME/../ssm-fwd-exec.sh"
  # スタブを aws という名前で PATH の先頭に置く
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  ln -s "$BATS_TEST_DIRNAME/stub/aws.sh" "$BATS_TEST_TMPDIR/bin/aws"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH"
  export STUB_STATE_DIR="$BATS_TEST_TMPDIR/state"
  mkdir -p "$STUB_STATE_DIR"
  : >"$STUB_STATE_DIR/pids"
  unset STUB_MODE STUB_RESPONSE SSM_FWD_WAIT_TIMEOUT
  BG_PID=
}

teardown() {
  if [ -n "$BG_PID" ]; then
    kill -KILL -- "-$BG_PID" 2>/dev/null || true
  fi
  # スタブが起動したプロセスが 1 つも残っていないこと
  local leftover=
  local pid
  while read -r pid; do
    if pid_alive "$pid"; then
      leftover="$leftover $pid"
      kill -KILL "$pid" 2>/dev/null || true
    fi
  done <"$STUB_STATE_DIR/pids"
  if [ -n "$leftover" ]; then
    echo "leftover processes:$leftover" >&2
    return 1
  fi
}

# プロセスが生きているか (ゾンビは除く)
pid_alive() {
  local stat
  stat=$(ps -o stat= -p "$1" 2>/dev/null) || return 1
  [[ "$stat" != Z* ]]
}

wait_for_file() {
  local _
  for _ in $(seq 1 100); do
    [ -e "$1" ] && return 0
    sleep 0.1
  done
  echo "timed out waiting for $1" >&2
  return 1
}

# 127.0.0.1:<port> に接続してスタブの応答を読む
read_port() {
  bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1" && cat <&3' _ "$1"
}

# 端末で Ctrl-C を押したときのように、ツールを専用のプロセスグループで起動する
# (ジョブ制御を有効にして起動したジョブは、pid がそのまま pgid になる。
#  ジョブ制御なしのバックグラウンドジョブと違い、INT/QUIT も無視されない)
start_in_new_group() {
  set -m
  "$CMD" "$@" </dev/null >"$BATS_TEST_TMPDIR/out" 2>"$BATS_TEST_TMPDIR/err" &
  BG_PID=$!
  set +m
}

wait_bg() {
  local rc=0
  wait "$BG_PID" || rc=$?
  BG_PID=
  return "$rc"
}

@test "uses AWS-StartPortForwardingSession without -h" {
  run --separate-stderr "$CMD" -t i-0123 -p 3306 true
  [ "$status" -eq 0 ]
  run cat "$STUB_STATE_DIR/args"
  [ "${lines[0]}" = ssm ]
  [ "${lines[1]}" = start-session ]
  [ "${lines[2]}" = --target ]
  [ "${lines[3]}" = i-0123 ]
  [ "${lines[4]}" = --document-name ]
  [ "${lines[5]}" = AWS-StartPortForwardingSession ]
  [ "${lines[6]}" = --parameters ]
  [[ "${lines[7]}" =~ ^\{\"portNumber\":\[\"3306\"\],\"localPortNumber\":\[\"[0-9]+\"\]\}$ ]]
}

@test "uses AWS-StartPortForwardingSessionToRemoteHost with -h" {
  run --separate-stderr "$CMD" -t i-0123 -p 5432 -h db.example.internal true
  [ "$status" -eq 0 ]
  run cat "$STUB_STATE_DIR/args"
  [ "${lines[5]}" = AWS-StartPortForwardingSessionToRemoteHost ]
  [[ "${lines[7]}" =~ ^\{\"host\":\[\"db.example.internal\"\],\"portNumber\":\[\"5432\"\],\"localPortNumber\":\[\"[0-9]+\"\]\}$ ]]
}

@test "stdout is only the command output and stderr is one line" {
  run --separate-stderr "$CMD" -t i-0123 -p 3306 -l 30123 echo hello-stdout
  [ "$status" -eq 0 ]
  [ "$output" = hello-stdout ]
  [ "$stderr" = "ssm-fwd-exec: 127.0.0.1:30123 -> i-0123:3306" ]
}

@test "remote host is shown in the connection info" {
  run --separate-stderr "$CMD" -t i-0123 -p 5432 -h db.example.internal -l 30124 true
  [ "$status" -eq 0 ]
  [ "$stderr" = "ssm-fwd-exec: 127.0.0.1:30124 -> db.example.internal:5432" ]
}

@test "exports SSM_FWD_HOST, SSM_FWD_PORT and -e variables" {
  run --separate-stderr "$CMD" -t i-0123 -p 3306 -l 30125 -e DB_PORT -e MYSQL_TCP_PORT -- \
    sh -c 'echo "$SSM_FWD_HOST $SSM_FWD_PORT $DB_PORT $MYSQL_TCP_PORT"'
  [ "$status" -eq 0 ]
  [ "$output" = "127.0.0.1 30125 30125 30125" ]
}

@test "chooses a free local port automatically" {
  run --separate-stderr "$CMD" -t i-0123 -p 3306 sh -c 'echo "$SSM_FWD_PORT"'
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^[0-9]+$ ]]
  [ "$output" -ge 20000 ]
  [ "$output" -le 32767 ]
  [ "$stderr" = "ssm-fwd-exec: 127.0.0.1:$output -> i-0123:3306" ]
}

@test "propagates the exit status of the command" {
  run --separate-stderr "$CMD" -t i-0123 -p 3306 sh -c 'exit 42'
  [ "$status" -eq 42 ]

  run --separate-stderr "$CMD" -t i-0123 -p 3306 false
  [ "$status" -eq 1 ]
}

@test "waits for the tunnel before running the command" {
  export STUB_MODE=delay STUB_RESPONSE=from-tunnel
  run --separate-stderr "$CMD" -t i-0123 -p 3306 -- \
    bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$SSM_FWD_PORT" && cat <&3'
  [ "$status" -eq 0 ]
  [ "$output" = from-tunnel ]
}

@test "passes command arguments as is" {
  run --separate-stderr "$CMD" -t i-0123 -p 3306 -- printf '[%s]\n' -u root 'a b' --
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '[%s]\n' -u root 'a b' --)" ]

  # -- が無くても、コマンド以降のオプションは解釈しない
  run --separate-stderr "$CMD" -t i-0123 -p 3306 printf '[%s]\n' -u -t -p
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '[%s]\n' -u -t -p)" ]
}

@test "passes stdin to the command" {
  run --separate-stderr bash -c 'echo from-stdin | "$1" -t i-0123 -p 3306 cat' _ "$CMD"
  [ "$status" -eq 0 ]
  [ "$output" = from-stdin ]
}

@test "starts \$SHELL when the command is omitted" {
  local shell="$BATS_TEST_TMPDIR/fake-shell"
  # shellcheck disable=SC2016 # fake-shell の中で展開する
  printf '#!/bin/sh\necho "fake-shell $SSM_FWD_PORT"\nexit 7\n' >"$shell"
  chmod +x "$shell"
  SHELL="$shell" run --separate-stderr "$CMD" -t i-0123 -p 3306 -l 30126
  [ "$status" -eq 7 ]
  [ "$output" = "fake-shell 30126" ]
}

@test "fails with the aws output when the session cannot be started" {
  export STUB_MODE=fail
  run --separate-stderr "$CMD" -t i-0123 -p 3306 echo should-not-run
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"TargetNotConnected"* ]]
  [[ "$stderr" == *"ssm-fwd-exec: failed to start SSM session"* ]]
}

@test "times out when the tunnel does not open" {
  export STUB_MODE=never SSM_FWD_WAIT_TIMEOUT=1
  run --separate-stderr "$CMD" -t i-0123 -p 3306 echo should-not-run
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"Starting session with SessionId"* ]]
  [[ "$stderr" == *"timed out waiting for the tunnel to open (1s)"* ]]
}

@test "Ctrl-C is left to the command and the tunnel survives" {
  local d=$BATS_TEST_TMPDIR
  # INT を自分で処理するコマンド (mysql のクエリキャンセルの代わり)
  start_in_new_group -t i-0123 -p 3306 -l 30127 -- bash -c '
    trap "echo caught >>\"$1/caught\"" INT
    touch "$1/ready"
    while [ ! -e "$1/go" ]; do sleep 0.1; done
    exit 5
  ' _ "$d"
  wait_for_file "$d/ready"

  # 端末の Ctrl-C と同じく、フォアグラウンドのプロセスグループ全体に INT を送る
  kill -INT -- "-$BG_PID"
  wait_for_file "$d/caught"
  sleep 0.3

  # トンネルはまだ使える
  run read_port 30127
  [ "$output" = hello ]

  touch "$d/go"
  local rc=0
  wait_bg || rc=$?
  [ "$rc" -eq 5 ]
  [ "$(cat "$d/caught")" = caught ]
}

@test "Ctrl-C kills a command that does not handle it and exits 130" {
  start_in_new_group -t i-0123 -p 3306 -- bash -c 'touch "$1/ready"; exec sleep 30' _ "$BATS_TEST_TMPDIR"
  wait_for_file "$BATS_TEST_TMPDIR/ready"
  kill -INT -- "-$BG_PID"
  local rc=0
  wait_bg || rc=$?
  [ "$rc" -eq 130 ]
}

@test "Ctrl-C while waiting for the tunnel exits 130" {
  export STUB_MODE=never
  start_in_new_group -t i-0123 -p 3306 echo should-not-run
  wait_for_file "$STUB_STATE_DIR/args"
  sleep 0.3
  kill -INT -- "-$BG_PID"
  local rc=0
  wait_bg || rc=$?
  [ "$rc" -eq 130 ]
  [ ! -s "$BATS_TEST_TMPDIR/out" ]
}

@test "SIGTERM terminates the command and the tunnel and exits 143" {
  local d=$BATS_TEST_TMPDIR
  start_in_new_group -t i-0123 -p 3306 -- bash -c 'echo $$ >"$1/cmd.pid"; exec sleep 30' _ "$d"
  wait_for_file "$d/cmd.pid"
  sleep 0.2

  # ツール本体だけに TERM を送る
  kill -TERM "$BG_PID"
  local rc=0
  wait_bg || rc=$?
  [ "$rc" -eq 143 ]
  run ! pid_alive "$(cat "$d/cmd.pid")"
}

@test "SIGHUP terminates the command and the tunnel and exits 129" {
  local d=$BATS_TEST_TMPDIR
  start_in_new_group -t i-0123 -p 3306 -- bash -c 'echo $$ >"$1/cmd.pid"; exec sleep 30' _ "$d"
  wait_for_file "$d/cmd.pid"
  sleep 0.2

  kill -HUP "$BG_PID"
  local rc=0
  wait_bg || rc=$?
  [ "$rc" -eq 129 ]
  run ! pid_alive "$(cat "$d/cmd.pid")"
}

@test "SIGTERM while waiting for the tunnel exits 143" {
  export STUB_MODE=never
  start_in_new_group -t i-0123 -p 3306 echo should-not-run
  wait_for_file "$STUB_STATE_DIR/args"
  sleep 0.3
  kill -TERM "$BG_PID"
  local rc=0
  wait_bg || rc=$?
  [ "$rc" -eq 143 ]
}

@test "escalates to SIGKILL when the tunnel ignores SIGTERM" {
  export STUB_MODE=ignore-term
  local start=$SECONDS
  run --separate-stderr "$CMD" -t i-0123 -p 3306 sh -c 'exit 3'
  [ "$status" -eq 3 ]
  # TERM のあと 3 秒待ってから KILL する
  [ $((SECONDS - start)) -ge 2 ]
}
