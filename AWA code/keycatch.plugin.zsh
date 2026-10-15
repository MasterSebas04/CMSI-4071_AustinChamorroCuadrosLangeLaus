# keycatch.plugin.zsh
# Captures keystrokes typed at the zsh prompt and appends them to a log file.
# Scope: your own interactive shell. Source this from ~/.zshrc or drop it in a
# plugin manager's path.
#
#   source /path/to/keycatch.plugin.zsh
#
# Toggle on/off at runtime:  keycatch-on / keycatch-off
# Log location (override before sourcing):  KEYCATCH_LOG

typeset -g KEYCATCH_LOG="${KEYCATCH_LOG:-${XDG_STATE_HOME:-$HOME/.local/state}/keycatch.log}"
typeset -g KEYCATCH_ENABLED=1

# Make sure the log directory exists.
[[ -d ${KEYCATCH_LOG:h} ]] || mkdir -p "${KEYCATCH_LOG:h}"

# --- core capture ----------------------------------------------------------
# $KEYS holds the raw bytes that triggered the current widget. We record them
# with an epoch-ms timestamp, one event per line, then hand off to the real
# builtin widget so normal typing/editing is unchanged.

_keycatch_record() {
  (( KEYCATCH_ENABLED )) || return 0
  # %b keeps control chars printable (e.g. \n, \t) instead of writing raw bytes.
  printf '%d\t%q\n' "$EPOCHSECONDS" "$KEYS" >> "$KEYCATCH_LOG" 2>/dev/null
}

# Wrap a widget: record the key, then call the original (.name = builtin).
_keycatch_self_insert() {
  _keycatch_record
  zle .self-insert
}

_keycatch_accept_line() {
  _keycatch_record
  zle .accept-line
}

_keycatch_backward_delete_char() {
  _keycatch_record
  zle .backward-delete-char
}

# --- enable / disable ------------------------------------------------------
keycatch-on() {
  KEYCATCH_ENABLED=1
  zle -N self-insert           _keycatch_self_insert
  zle -N accept-line           _keycatch_accept_line
  zle -N backward-delete-char  _keycatch_backward_delete_char
  print -r -- "keycatch: on  ->  $KEYCATCH_LOG"
}

keycatch-off() {
  KEYCATCH_ENABLED=0
  # Restore the builtin widgets.
  zle -A .self-insert          self-insert
  zle -A .accept-line          accept-line
  zle -A .backward-delete-char backward-delete-char
  print -r -- "keycatch: off"
}

# zmodload for $EPOCHSECONDS; harmless if already loaded.
zmodload zsh/datetime 2>/dev/null

# Auto-enable on source.
keycatch-on
