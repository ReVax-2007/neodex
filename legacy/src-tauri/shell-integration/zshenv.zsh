# neoDEX shell integration for zsh. Written by neoDEX each time a shell starts, so edits here
# are overwritten. Turn it off with NEODEX_SHELL_INTEGRATION=0 in neoDEX's environment.
#
# neoDEX starts zsh with ZDOTDIR pointing at this file's folder, so zsh reads this file instead
# of your .zshenv. It puts ZDOTDIR back the way it was, loads your own .zshenv, and in
# interactive shells adds prompt hooks. zsh then reads .zprofile, .zshrc and .zlogin from your
# own ZDOTDIR (or $HOME) as usual. Your dotfiles are never changed.
#
# The hooks tell neoDEX where the shell is and what it's doing:
#   OSC 7            file://host/cwd (URL-encoded), before each prompt
#   OSC 133;A        a prompt starts
#   OSC 133;C        a command is about to run
#   OSC 133;D;<n>    the command finished with exit status n

# ZDOTDIR as it was when neoDEX started the shell; unset means zsh uses $HOME.
if [[ -n ${NEODEX_ZDOTDIR+x} ]]; then
  builtin export ZDOTDIR=$NEODEX_ZDOTDIR
  builtin unset NEODEX_ZDOTDIR
else
  builtin unset ZDOTDIR
fi

# Your own .zshenv. It may set ZDOTDIR itself; zsh reads the rest of your files from there.
if [[ -r ${ZDOTDIR-$HOME}/.zshenv ]]; then
  builtin source -- "${ZDOTDIR-$HOME}/.zshenv"
fi

if [[ -o interactive && ${NEODEX_SHELL_INTEGRATION-1} != 0 ]]; then
  # REPLY=$1 percent-encoded byte by byte, keeping / and RFC 3986 unreserved characters.
  _neodex_urlencode() {
    builtin emulate -L zsh
    builtin local LC_ALL=C c
    REPLY=
    for c in ${(s::)1}; do
      if [[ $c == [A-Za-z0-9/._~-] ]]; then
        REPLY+=$c
      else
        builtin printf -v c '%%%02X' "'$c"
        REPLY+=$c
      fi
    done
  }

  _neodex_precmd() {
    builtin local ret=$? REPLY
    if (( ${+_neodex_running} )); then
      builtin unset _neodex_running
      builtin print -rn -- $'\e]133;D;'$ret$'\a'
    fi
    _neodex_urlencode $PWD
    builtin print -rn -- $'\e]7;file://'$HOST$REPLY$'\a\e]133;A\a'
    return $ret
  }

  _neodex_preexec() {
    builtin typeset -g _neodex_running=1
    builtin print -rn -- $'\e]133;C\a'
  }

  # Installed at the first prompt rather than now, so they run after the precmd hooks your
  # .zshrc adds: 133;A is then the last thing printed before your prompt.
  _neodex_init() {
    builtin local ret=$?
    add-zsh-hook -d precmd _neodex_init
    add-zsh-hook precmd _neodex_precmd
    add-zsh-hook preexec _neodex_preexec
    _neodex_precmd
    return $ret
  }

  builtin autoload -Uz add-zsh-hook
  add-zsh-hook precmd _neodex_init
fi
