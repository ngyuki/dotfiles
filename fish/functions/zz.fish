function zz
  set -l result (
    command zoxide query --list -- $argv |
    FZF_DEFAULT_OPTS=$_ZO_FZF_OPTS command fzf --expect=enter,alt-enter --preview 'ls -alF --color=always {}'
  )
  set -l rc $status
  test $status -eq 0; or return $status
  test (count $result) -ge 2; or return 1

  set -l key $result[1]
  set -l dir $result[2]

  # tmux のキーバインドからの呼び出しでは常に新しいセッション
  if set -q _ZZ_TMUX_BIND_KEY
    set key alt-enter
  end

  switch $key
    case enter
      __zoxide_cd -- "$dir"
    case alt-enter
      set -l session (path basename "$dir")

      # セッション名に `.` や `:` が含まれるとターゲット指定として解釈できないため、
      # 名前の完全一致でセッション ID を探し、ID でターゲットを指定する
      #
      # new-session -A だとセッションが存在するときにポップアップ内でセッションにアタッチしてしまう
      # なので既存セッションの有無で処理を振り分ける
      set -l id (
        command tmux list-sessions -F '#{session_id}'\t'#{session_name}' 2>/dev/null |
        while read -l -d \t sid sname
          test "$sname" = "$session"; and echo $sid; and break
        end
      )
      if test -z "$id"
        set id (command tmux new-session -d -P -F '#{session_id}' -s "$session" -c "$dir"); or return 1
      end
      command tmux switch-client -t "$id"
  end
end
