# fish reads this in a Whir pane, after your own config. For fish 3, it tells
# Whir which folder you are in at each prompt, where each command's output
# starts and stops, and how the command ended.
status is-interactive; or return
# fish 4 and later do all of this themselves.
test (string split -f1 . -- $version) -ge 4 2>/dev/null; and return
set -q __whir_marks; and return
set -g __whir_marks 1

function __whir_folder --on-event fish_prompt
    printf '\e]7;file://%s%s\a' $hostname (string escape --style=url -- $PWD)
end

function __whir_preexec --on-event fish_preexec
    set -g __whir_ran 1
    # With the command itself, unless you began it with a space to keep it to
    # yourself, as fish keeps it out of your history.
    if test -n "$argv[1]"; and not string match -q ' *' -- "$argv[1]"; and test (string length -- "$argv[1]") -le 2000
        printf '\e]133;C;cmdline_url=%s\a' (string escape --style=url -- "$argv[1]")
    else
        printf '\e]133;C\a'
    end
end

function __whir_postexec --on-event fish_postexec
    set -g __whir_status $status
end

function __whir_prompt --on-event fish_prompt
    if set -q __whir_ran
        set -e __whir_ran
        printf '\e]133;D;%d\a' $__whir_status
    end
    # Back at a prompt, waiting for the next command.
    printf '\e]7777;whir-prompt\a'
end
