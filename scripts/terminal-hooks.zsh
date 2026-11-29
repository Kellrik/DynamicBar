# Dynamic Bar: limited per-TTY metadata.
# Full command lines and arguments are not recorded by this hook.
[[ -o interactive && -n $TTY ]] || return 0
autoload -Uz add-zsh-hook
zmodload zsh/datetime
(umask 077; mkdir -p "$HOME/.config/btt/cache/terminal"; chmod 700 "$HOME/.config/btt/cache/terminal")
typeset -g _db_started=0 _db_command='' _db_exit='' _db_elapsed='' _db_running=0
_db_publish() {
  local dest="$HOME/.config/btt/cache/terminal/${TTY:t}.state"
  local tmp="${dest}.$$"
  (umask 077; printf '%s\0' "$PWD" "$$" "$_db_running" "$_db_command" "$_db_started" "$_db_exit" "$_db_elapsed" "$VIRTUAL_ENV" "$CONDA_PREFIX" "$PATH" "$ZSH_VERSION" "$EPOCHREALTIME" > "$tmp" && mv -f -- "$tmp" "$dest")
}
_db_preexec() {
  _db_started=$EPOCHREALTIME
  # Only first simple token; never publish arguments or complete history.
  local word=${1%%[[:space:]]*}
  if [[ -n $word && $word != *[^a-zA-Z0-9_./-]* ]]; then _db_command=$word; else _db_command='command'; fi
  _db_running=1
  _db_publish
}
_db_precmd() {
  local result=$?
  if (( _db_running )); then
    _db_exit=$result
    _db_elapsed=$(( EPOCHREALTIME - _db_started ))
  fi
  _db_running=0
  _db_publish
  return 0
}
# Idempotent when re-sourced.
add-zsh-hook -d preexec _db_preexec 2>/dev/null
add-zsh-hook -d precmd _db_precmd 2>/dev/null
add-zsh-hook preexec _db_preexec
add-zsh-hook precmd _db_precmd
_db_publish
