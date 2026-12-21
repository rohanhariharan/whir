# zsh reads this in a Whir pane where it would have read your .zshenv, so it
# starts by reading that. All it adds is a note to Whir of where each command's
# output starts and stops, how the command ended, and which folder you are in.
if (( ${+WHIR_ZDOTDIR} )); then
  export ZDOTDIR=$WHIR_ZDOTDIR
  unset WHIR_ZDOTDIR
else
  unset ZDOTDIR
fi
[[ -r ${ZDOTDIR:-$HOME}/.zshenv ]] && source "${ZDOTDIR:-$HOME}/.zshenv"

if [[ -o interactive ]]; then
  _whir_preexec() {
    _whir_ran=1
    # zsh writes this before anything else once a command is over.
    [[ ${PROMPT_EOL_MARK-} == *whir-end* ]] ||
      PROMPT_EOL_MARK=$'%{\e]7777;whir-end\a%}'${PROMPT_EOL_MARK-'%B%S%#%s%b'}
    # With the command itself, unless you began it with a space to keep it to
    # yourself, as you would from zsh's history.
    if [[ -n $1 && $1 != ' '* && ${#1} -le 2000 ]]; then
      emulate -L zsh -o extended_glob -o no_multibyte
      local match mbegin mend MATCH MBEGIN MEND
      printf '\e]133;C;cmdline_url=%s\a' "${1//(#m)[^a-zA-Z0-9\/_.~-]/%${(l:2::0:)$(( [##16]#MATCH ))}}"
    else
      printf '\e]133;C\a'
    fi
  }
  _whir_precmd() {
    local code=$?
    if (( ${_whir_ran:-0} )); then
      _whir_ran=0
      printf '\e]133;D;%d\a' $code
    fi
    # Where you are, and back at a prompt, waiting for the next command.
    emulate -L zsh -o extended_glob -o no_multibyte
    local match mbegin mend MATCH MBEGIN MEND
    printf '\e]7;file://%s%s\a\e]7777;whir-prompt\a' "$HOST" "${PWD//(#m)[^a-zA-Z0-9\/_.~-]/%${(l:2::0:)$(( [##16]#MATCH ))}}"
  }
  typeset -ga preexec_functions precmd_functions
  preexec_functions+=(_whir_preexec)
  precmd_functions=(_whir_precmd $precmd_functions)
fi
