# zsh reads this in a Whir pane where it would have read your .zshenv, so it
# starts by reading that. All it adds is a note to Whir of where each command's
# output starts and stops, and of how the command ended.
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
    printf '\e]133;C\a'
  }
  _whir_precmd() {
    local code=$?
    (( ${_whir_ran:-0} )) || return 0
    _whir_ran=0
    printf '\e]133;D;%d\a' $code
  }
  typeset -ga preexec_functions precmd_functions
  preexec_functions+=(_whir_preexec)
  precmd_functions=(_whir_precmd $precmd_functions)
fi
