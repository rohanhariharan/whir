# bash reads this in a Whir pane in place of ~/.bashrc. A login shell would skip
# it, so Whir starts bash as an ordinary interactive one, and this reads your
# login files the way a login shell would. All it adds is a note to Whir of
# where each command's output starts and stops, how the command ended, and
# which folder you are in.
[ -r /etc/profile ] && . /etc/profile
if [ -r ~/.bash_profile ]; then . ~/.bash_profile
elif [ -r ~/.bash_login ]; then . ~/.bash_login
elif [ -r ~/.profile ]; then . ~/.profile
fi

if [[ $- == *i* && -z ${_whir_marks-} ]]; then
  _whir_marks=1
  # At a prompt, until a command starts.
  _whir_waiting=0
  _whir_ran=0
  _whir_status=0
  _whir_histno=

  # $1 with anything but plain letters written as %XX, into _whir_out.
  _whir_url() {
    local LC_ALL=C text=$1 out= c i n
    for (( i = 0; i < ${#text}; i++ )); do
      c=${text:i:1}
      case $c in
        [a-zA-Z0-9/_.~-]) out+=$c ;;
        *)
          # Bytes past 127 come out negative.
          printf -v n '%d' "'$c"
          printf -v c '%%%02X' $(( n < 0 ? n + 256 : n ))
          out+=$c ;;
      esac
    done
    _whir_out=$out
  }

  # bash has no hook for a command starting, so this rides on the DEBUG trap,
  # which runs before every simple command: only the first after a prompt counts.
  _whir_preexec() {
    (( _whir_waiting )) || return 0
    [[ -n ${COMP_LINE-} || $BASH_COMMAND == _whir_* ]] && return 0
    _whir_waiting=0
    _whir_ran=1
    # With the command itself, if it went into your history: one begun with a
    # space, or left out some other way, stays yours.
    local line
    line=$(HISTTIMEFORMAT= builtin history 1 2>/dev/null)
    if [[ $line =~ ^[[:space:]]*([0-9]+)[*]?[[:space:]]+(.*)$ ]] &&
       [[ ${BASH_REMATCH[1]} != "$_whir_histno" ]] && (( ${#BASH_REMATCH[2]} <= 2000 )); then
      _whir_url "${BASH_REMATCH[2]}"
      printf '\e]133;C;cmdline_url=%s\a' "$_whir_out"
    else
      printf '\e]133;C\a'
    fi
  }

  # First in PROMPT_COMMAND, so the exit code is the command's, and passed on
  # for anything of yours that reads it.
  _whir_keep_status() {
    _whir_status=$?
    return $_whir_status
  }

  # Last in PROMPT_COMMAND, so nothing of yours there counts as a command.
  _whir_precmd() {
    if (( _whir_ran )); then
      _whir_ran=0
      printf '\e]133;D;%d\a' "$_whir_status"
    fi
    local line
    line=$(HISTTIMEFORMAT= builtin history 1 2>/dev/null)
    [[ $line =~ ^[[:space:]]*([0-9]+) ]] && _whir_histno=${BASH_REMATCH[1]}
    # Where you are, and back at a prompt, waiting for the next command.
    _whir_url "$PWD"
    printf '\e]7;file://%s%s\a\e]7777;whir-prompt\a' "$HOSTNAME" "$_whir_out"
    _whir_waiting=1
  }

  _whir_yours=${PROMPT_COMMAND-}
  while [[ $_whir_yours == *[\;[:space:]] ]]; do _whir_yours=${_whir_yours%?}; done
  PROMPT_COMMAND="_whir_keep_status${_whir_yours:+; $_whir_yours}; _whir_precmd"
  unset _whir_yours
  trap '_whir_preexec' DEBUG
fi
