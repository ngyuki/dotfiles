################################################################################
### .bashrc

# Note: シェルの開始時に読まれるファイル
#   ログインシェル: /etc/profile -> ~/.bash_profile (なければ ~/.bash_login, ~/.profile)
#   対話シェル: ~/.bashrc
#   非対話シェル: BASH_ENV に設定したファイルのみ
#
#   /etc/bashrc は bash 自身は読まず ~/.bashrc から読まれる
#   bash -c <command> は非対話シェルなので BASH_ENV 以外は読まれない
#   ssh <host> <command> は非対話シェルだが例外的に ~/.bashrc が読まれる
#     stdin がソケットかつ SHLVL < 2 のとき、bash は rshd/sshd 経由と判定して ~/.bashrc を読む
#
# Note: claude code の Bash ツール
#   セッション開始時にログインシェルで ~/.bash_profile (-> ~/.bashrc) を読み、以下を取り込む
#     エイリアス・関数・shopt はスナップショット (~/.claude/shell-snapshots/) に保存される
#   PATH 以外の環境変数はスナップショットには書かれない
#     ターミナルから claude を起動した場合は、起動したシェルの環境変数がそのまま引き継がれる
#     claude desktop 経由の場合は、セッション開始時にログインシェルから取り込まれる
#   スナップショットの末尾で PATH が claude code 本体の PATH に上書きされる
#   Bash ツールは `bash -c 'source <snapshot> && eval <command>'` で実行される
#     stdin がソケットかつ SHLVL=0 のため ssh と同じ判定で毎回 ~/.bashrc も読まれる
#     ~/.bashrc で PATH を変更してもスナップショットで上書きされるので効かない
#
# Note: claude desktop -> WSL -> claude code
#   WSL 側でサーバ (~/.claude/remote/srv/*/server) が起動し、claude code はその子プロセスとして実行される
#   別セッションを開始しても claude desktop を再起動しても、サーバプロセスは同じものが共用される
#   セッション開始時にログインシェルで ~/.bash_profile が実行され、環境変数はそこから Bash ツールに渡される
#   ただしスナップショットの末尾に claude code 本体の PATH が書き込まれるため、PATH だけはそれで上書きされる
#   claude code 本体の PATH はサーバ起動時に決まるので、PATH の変更はサーバを再起動しないと反映されない
#   公式の手順ではないが `pkill -f .claude/remote/srv/` でサーバは再起動できる

export PATH=/zxc:$PATH

# Source global definitions
if [ -f /etc/bashrc ]; then
  . /etc/bashrc
fi

# `bash -c <command>` では .bashrc は読まれないが例外的に `ssh <host> <command>` では読まれる
# ので、揃えるために非対話モードでは処理しない
if [[ ! $- =~ i && "$CLAUDE_CODE_ENTRYPOINT" != "claude-desktop" ]]; then
  return
fi

# prompt
PS1='\e]0;\w\007\n\e[1;36m\w \[\e[0;31m\](SHELL=$SHELL)\n\[\e[0;37m\]\$ \[\e[0m\]'

# umask
umask 0022

# alias
alias ls='ls --color=auto'
alias la='ls -A'
alias ll='ls -alF'
alias l.='ls -d .*'
alias l='ls -CF'
alias vi='vim'

# autocd/globstar
shopt -s autocd
shopt -s globstar

# less enable line number, prompt, raw
alias less='less -NMR'

# automatically correct mistyped directory names on cd
shopt -s cdspell

# histappend
shopt -s histappend

# check the window size after each command and, if necessary,
# update the values of LINES and COLUMNS.
shopt -s checkwinsize

# @ から始まる単語の保管を無効にする
shopt -u hostcomplete

# share_history
function _share_history {
    history -a
}
if [[ ";$PROMPT_COMMAND;" != *";_share_history;"* ]]; then
    PROMPT_COMMAND="_share_history;$PROMPT_COMMAND";
fi

# history
HISTSIZE=9999
HISTFILESIZE=$HISTSIZE
HISTTIMEFORMAT='[%y/%m/%d %H:%M:%S] '
HISTCONTROL=ignoreboth
HISTIGNORE='halt *:shutdown *:reboot *:poweroff *'
if [[ ${FENCE_SANDBOX:-} == 1 ]]; then
  HISTFILE=/dev/null
fi

# grep options
if hash grep 2>/dev/null; then
    grep_options=()
    if echo | grep '--color=auto' '' >/dev/null 2>&1; then
        grep_options+=('--color=auto')
    fi
    if echo | grep '--exclude-dir=.svn,.git' '' >/dev/null 2>&1; then
        grep_options+=('--exclude-dir=.svn,.git')
    elif echo | grep '--exclude=.svn,.git' '' >/dev/null 2>&1; then
        grep_options+=('--exclude=.svn,.git')
    fi
    alias grep="grep ${grep_options[@]}"
    alias egrep="egrep ${grep_options[@]}"
    alias fgrep="fgrep ${grep_options[@]}"

    unset grep_options
fi

# delay
PROMPT_COMMAND=(dotfiles_bashrc_delay "${PROMPT_COMMAND[@]}")
dotfiles_bashrc_delay() {
  local status=$? arr=() cmd

  # 自身を PROMPT_COMMAND から除外
  for cmd in "${PROMPT_COMMAND[@]}"; do
    [[ "$cmd" != "dotfiles_bashrc_delay" ]] && arr+=("$cmd")
  done
  PROMPT_COMMAND=("${arr[@]}")

  # 1回限りの実行なので関数自体を削除
  unset -f dotfiles_bashrc_delay

  # mise
  if command -v mise &>/dev/null; then
    eval "$(mise activate bash)"
  fi

  # direnv
  if command -v direnv &>/dev/null; then
    eval "$(direnv hook bash)"
  fi

  # awscli
  if command -v aws_completer &>/dev/null; then
    complete -C aws_completer aws
  fi

  # 元の終了ステータスを復元
  return "$status"
}
