# claude 終了時に最後の作業ディレクトリへ cd する
#
# claude 内で /cd によりカレントディレクトリを変更しても、終了後のシェルには反映されない。
# そこで、一時ファイルを CLAUDE_EXIT_CWD_FILE で渡し、SessionEnd で cwd をそのファイルに書き出す。
# claude コマンドの終了後にそのファイルが空でなければ、そのディレクトリへ cd する。
#
# ~/.claude/settings.json に次のフックを設定しておくこと:
#
#   "hooks": {
#     "SessionEnd": [
#       {
#         "hooks": [
#           {
#             "type": "command",
#             "command": "[ -n \"$CLAUDE_EXIT_CWD_FILE\" ] && jq -r .cwd > \"$CLAUDE_EXIT_CWD_FILE\" || true"
#           }
#         ]
#       }
#     ]
#   }
#
# フックは stdin で受け取る JSON の .cwd を書き出す。
# CLAUDE_EXIT_CWD_FILE が未設定（このラッパーを経由せず起動した場合）は何もしない。

function claude --wraps claude
    set -l f (mktemp -t claude-exit-cwd.XXXXXX)
    env \
        -u http_proxy \
        -u https_proxy \
        -u HTTP_PROXY \
        -u HTTPS_PROXY \
        CLAUDE_EXIT_CWD_FILE=$f \
        claude $argv
    set -l st $status
    if test -s $f
        set -l d (cat $f)
        if test -d "$d"; and test "$d" != "$PWD"
            cd $d
        end
    end
    rm -f $f
    return $st
end
