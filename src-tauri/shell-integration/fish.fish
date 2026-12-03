# neoDEX shell integration for fish. Written by neoDEX each time a shell starts, so edits here
# are overwritten. Turn it off with NEODEX_SHELL_INTEGRATION=0 in neoDEX's environment.
#
# neoDEX adds this file's data folder to the front of XDG_DATA_DIRS, so fish reads this file
# from vendor_conf.d before your config.fish. It puts XDG_DATA_DIRS back the way it was, and in
# interactive shells adds event handlers. Your dotfiles are never changed.
#
# The handlers tell neoDEX where the shell is and what it's doing:
#   OSC 7            file://host/cwd (URL-encoded), before each prompt
#   OSC 133;A        a prompt starts
#   OSC 133;C        a command is about to run
#   OSC 133;D;<n>    the command finished with exit status n

# XDG_DATA_DIRS as it was when neoDEX started the shell; unset means it wasn't set.
if set -q NEODEX_XDG_DATA_DIRS
    set -gx XDG_DATA_DIRS $NEODEX_XDG_DATA_DIRS
    set -e -g NEODEX_XDG_DATA_DIRS
else
    set -e -g XDG_DATA_DIRS
end

if status is-interactive; and test "$NEODEX_SHELL_INTEGRATION" != 0
    function __neodex_prompt --on-event fish_prompt
        printf '\e]7;file://%s%s\a\e]133;A\a' $hostname (string escape --style=url -- $PWD)
    end

    function __neodex_preexec --on-event fish_preexec
        printf '\e]133;C\a'
    end

    function __neodex_postexec --on-event fish_postexec
        set -l ret $status
        printf '\e]133;D;%s\a' $ret
    end
end
