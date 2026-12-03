# neoDEX shell integration for bash. Written by neoDEX each time a shell starts, so edits here
# are overwritten. Turn it off with NEODEX_SHELL_INTEGRATION=0 in neoDEX's environment.
#
# neoDEX starts bash as `bash --rcfile <this file> -i` instead of `bash -l`, because a login
# shell ignores --rcfile. So this file first does what a login shell does: it reads
# /etc/profile, then the first of ~/.bash_profile, ~/.bash_login and ~/.profile (which
# usually reads ~/.bashrc). Then, in interactive shells, it adds prompt hooks. Your dotfiles
# are never changed.
#
# The hooks tell neoDEX where the shell is and what it's doing:
#   OSC 7            file://host/cwd (URL-encoded), before each prompt
#   OSC 133;A        a prompt starts
#   OSC 133;C        a command is about to run
#   OSC 133;D;<n>    the command finished with exit status n

if [ -r /etc/profile ]; then
  . /etc/profile
fi
if [ -r ~/.bash_profile ]; then
  . ~/.bash_profile
elif [ -r ~/.bash_login ]; then
  . ~/.bash_login
elif [ -r ~/.profile ]; then
  . ~/.profile
fi

if [[ $- == *i* && ${NEODEX_SHELL_INTEGRATION-1} != 0 ]]; then
  # REPLY=$1 percent-encoded byte by byte, keeping / and RFC 3986 unreserved characters.
  _neodex_urlencode() {
    local LC_ALL=C s=$1 c i
    REPLY=
    for (( i = 0; i < ${#s}; i++ )); do
      c=${s:i:1}
      case $c in
        [A-Za-z0-9/._~-]) REPLY+=$c ;;
        # "'c" is the byte's value, signed in bash 3.2: mask it.
        *) printf -v c '%d' "'$c"; printf -v c '%%%02X' $(( c & 255 )); REPLY+=$c ;;
      esac
    done
  }

  # First in PROMPT_COMMAND: reports how the command ended, and leaves $? as it was.
  _neodex_precmd() {
    local ret=$?
    if [[ -n ${_neodex_running-} ]]; then
      _neodex_running=
      printf '\033]133;D;%s\a' "$ret"
    fi
    return $ret
  }

  # Last in PROMPT_COMMAND, after your own: the folder, then the prompt mark.
  _neodex_prompt_start() {
    local ret=$? REPLY
    _neodex_urlencode "$PWD"
    printf '\033]7;file://%s%s\a\033]133;A\a' "$HOSTNAME" "$REPLY"
    _neodex_at_prompt=1
    return $ret
  }

  # bash before 4.4 has no PS0: a DEBUG trap notices the first command after a prompt.
  # Skipped while completion runs; an empty line goes straight to PROMPT_COMMAND.
  _neodex_preexec() {
    [[ -n ${_neodex_at_prompt-} && -z ${COMP_LINE-} ]] || return 0
    _neodex_at_prompt=
    [[ $BASH_COMMAND == _neodex_precmd ]] && return 0
    _neodex_running=1
    printf '\033]133;C\a'
    return 0
  }

  if (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4) )); then
    # PS0 is printed after a command line is read, before it runs. The array subscript is
    # arithmetic, so expanding it sets _neodex_running in this shell and prints nothing.
    PS0+='${_neodex_null[_neodex_running=1]-}'$'\033]133;C\a'
  elif [[ -z $(trap -p DEBUG) ]]; then
    # Your own DEBUG trap wins: then commands aren't reported, only prompts and folders.
    trap '_neodex_preexec' DEBUG
  fi

  # bash 5.1+ allows PROMPT_COMMAND to be an array; keep whichever form you use.
  if [[ $(declare -p PROMPT_COMMAND 2>/dev/null) == "declare -a"* ]]; then
    PROMPT_COMMAND=(_neodex_precmd "${PROMPT_COMMAND[@]}" _neodex_prompt_start)
  else
    PROMPT_COMMAND=_neodex_precmd$'\n'${PROMPT_COMMAND:+$PROMPT_COMMAND$'\n'}_neodex_prompt_start
  fi
fi
