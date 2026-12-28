#!/usr/bin/env bats
#
# オプションのパースとバリデーションのテスト (aws は使わない)
#

bats_require_minimum_version 1.5.0

setup() {
  CMD="$BATS_TEST_DIRNAME/../ssm-fwd-exec.sh"
  # aws が呼ばれたら分かるように、失敗するだけの aws を PATH の先頭に置く
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\necho "aws must not be called" >&2\nexit 99\n' >"$BATS_TEST_TMPDIR/bin/aws"
  chmod +x "$BATS_TEST_TMPDIR/bin/aws"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

teardown() {
  if [ -n "${LISTENER_PID:-}" ]; then
    kill "$LISTENER_PID" 2>/dev/null || true
    wait "$LISTENER_PID" 2>/dev/null || true
  fi
}

# usage エラー (exit 2) で、stderr にメッセージが出ることを確かめる
assert_usage_error() {
  local pattern=$1
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [[ "$stderr" == *"$pattern"* ]]
}

@test "--help prints usage to stdout and exits 0" {
  run --separate-stderr "$CMD" --help
  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: ssm-fwd-exec -t <target> -p <remote-port>"* ]]
  [ -z "$stderr" ]
}

@test "--help after other options" {
  run --separate-stderr "$CMD" -t i-123 --help
  [ "$status" -eq 0 ]
  [[ "$output" == Usage:* ]]
}

@test "no arguments" {
  run --separate-stderr "$CMD"
  assert_usage_error "option -t is required"
}

@test "missing -t" {
  run --separate-stderr "$CMD" -p 3306
  assert_usage_error "option -t is required"
}

@test "empty -t" {
  run --separate-stderr "$CMD" -t '' -p 3306
  assert_usage_error "option -t is required"
}

@test "missing -p" {
  run --separate-stderr "$CMD" -t i-123
  assert_usage_error "option -p is required"
}

@test "option without value" {
  local opt
  for opt in -t -p -h -l -e; do
    run --separate-stderr "$CMD" -t i-123 -p 3306 "$opt"
    assert_usage_error "option $opt requires a value"
  done
}

@test "invalid -p" {
  local v
  for v in abc 0 65536 -1 1.5 123456 ''; do
    run --separate-stderr "$CMD" -t i-123 -p "$v"
    if [ -z "$v" ]; then
      assert_usage_error "option -p is required"
    else
      assert_usage_error "invalid port number for -p: $v"
    fi
  done
}

@test "invalid -l" {
  local v
  for v in abc 0 65536 ''; do
    run --separate-stderr "$CMD" -t i-123 -p 3306 -l "$v"
    assert_usage_error "invalid port number for -l: $v"
  done
}

@test "invalid -h" {
  local v
  for v in '' 'db host' 'a"b' 'a\b' 'a,b' 'a]b'; do
    run --separate-stderr "$CMD" -t i-123 -p 3306 -h "$v"
    assert_usage_error "invalid host for -h: $v"
  done
}

@test "invalid -e" {
  local v
  for v in 1A A-B 'A B' '' 'A=B' 'あ'; do
    run --separate-stderr "$CMD" -t i-123 -p 3306 -e OK_NAME -e "$v"
    assert_usage_error "invalid environment variable name for -e: $v"
  done
}

@test "unknown option" {
  run --separate-stderr "$CMD" -t i-123 -p 3306 -x
  assert_usage_error "unknown option: -x"

  run --separate-stderr "$CMD" --target i-123
  assert_usage_error "unknown option: --target"
}

@test "duplicated option" {
  local opt
  for opt in -t -p -h -l; do
    run --separate-stderr "$CMD" -t i-123 -p 3306 "$opt" 1 "$opt" 2
    assert_usage_error "option $opt specified more than once"
  done
}

@test "options after the command are not parsed" {
  # -x は mysql 側のオプションとして扱われ、パースエラーにならない。
  # -p が無いので、その前でエラーになるのは -p の不足だけ
  run --separate-stderr "$CMD" -t i-123 mysql -x
  assert_usage_error "option -p is required"
}

@test "invalid SSM_FWD_WAIT_TIMEOUT" {
  SSM_FWD_WAIT_TIMEOUT=abc run --separate-stderr "$CMD" -t i-123 -p 3306
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"invalid SSM_FWD_WAIT_TIMEOUT: abc"* ]]
}

@test "local port in use" {
  command -v socat >/dev/null || skip "socat is not installed"
  local port=$((20000 + RANDOM % 12768))
  socat "TCP-LISTEN:$port,bind=127.0.0.1,reuseaddr,fork" SYSTEM:true &
  LISTENER_PID=$!
  local _
  for _ in $(seq 1 50); do
    (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break
    sleep 0.1
  done

  run --separate-stderr "$CMD" -t i-123 -p 3306 -l "$port"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"local port $port is already in use"* ]]
  [[ "$stderr" != *"aws must not be called"* ]]
}
