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

# Wrap a widget: record the key, then call the widget that was bound BEFORE us
# (saved as _keycatch_orig_<name>), not the builtin, so other plugins that wrap
# the same widgets (e.g. async-ghost) keep working in either load order.
# $1 is the widget name; $WIDGET can't be used because it holds the caller's
# saved name when another plugin's wrapper calls into ours.
_keycatch_wrap() {
  _keycatch_record
  zle "_keycatch_orig_$1"
}

for w in self-insert accept-line backward-delete-char; do
  eval "_keycatch_w_$w() { _keycatch_wrap $w }"
done
# Wrap only the first time this file is loaded in a shell; see the same check
# in async-ghost.plugin.zsh for why wrapping twice loops forever.
if (( ! ${+_KEYCATCH_WRAPPED} )); then
  typeset -g _KEYCATCH_WRAPPED=1
  for w in self-insert accept-line backward-delete-char; do
    zle -A "$w" "_keycatch_orig_$w"     # remember whatever is bound now
    zle -N "$w" "_keycatch_w_$w"
  done
fi

# --- enable / disable ------------------------------------------------------
# The wrappers stay installed; off just stops recording. Rebinding widgets here
# would also remove any plugin that wrapped them after us.
keycatch-on() {
  KEYCATCH_ENABLED=1
  print -r -- "keycatch: on  ->  $KEYCATCH_LOG"
}

keycatch-off() {
  KEYCATCH_ENABLED=0
  print -r -- "keycatch: off"
}

# zmodload for $EPOCHSECONDS; harmless if already loaded.
zmodload zsh/datetime 2>/dev/null

# Auto-enable on source.
keycatch-on
