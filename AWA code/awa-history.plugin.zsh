# awa-history.plugin.zsh
# Saves every command you run into AWA's local SQLite database, and offers
# past commands back as suggestions for async-ghost.
#
#   source /path/to/awa-history.plugin.zsh      (before async-ghost.plugin.zsh)
#
# Commands:
#   awa-history [n]          show your last n saved commands (default 10)
#   awa-history-max <n>      keep only the newest n commands (default 1000)
#   awa-clear                delete all saved history (asks first; works even if AWA is off)
#
# Requires the sqlite3 command-line tool (preinstalled on macOS).

typeset -g AWA_DIR="${AWA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/awa}"
typeset -g AWA_DB="$AWA_DIR/awa.db"
typeset -g AWA_SCHEMA="${${(%):-%x}:A:h}/db/schema.sql"

zmodload zsh/datetime 2>/dev/null   # $EPOCHREALTIME for command timing

# Quote a string as an SQL literal: it's -> 'it''s'
_awa_sql_quote() { local q="'"; print -r -- "$q${1//$q/$q$q}$q"; }

_awa_sql() { sqlite3 -batch -cmd '.timeout 500' "$AWA_DB" "$@" 2>/dev/null; }

# Create the database the first time (SRS 2.1.2.1).
_awa_db_init() {
  [[ -d $AWA_DIR ]] || mkdir -p "$AWA_DIR"
  if ! command -v sqlite3 >/dev/null; then
    print -u2 "awa-history: sqlite3 not found, history disabled"
    return 1
  fi
  [[ -r $AWA_SCHEMA ]] || { print -u2 "awa-history: missing $AWA_SCHEMA"; return 1; }
  _awa_sql < "$AWA_SCHEMA" >/dev/null
}

# --- record each command ------------------------------------------------------
typeset -g _AWA_ROW="" _AWA_START=""

# preexec runs right after Enter, before the command starts (SRS 2.1.2.2).
_awa_preexec() {
  local cmd=${1%%$'\n'}
  _AWA_ROW="" _AWA_START=$EPOCHREALTIME
  [[ -z ${cmd//[[:space:]]/} || $cmd == ' '* ]] && return   # skip blank / space-prefixed (private) lines
  _AWA_ROW=$(_awa_sql "INSERT INTO commands (command, cwd) VALUES ($(_awa_sql_quote "$cmd"), $(_awa_sql_quote "$PWD")); SELECT last_insert_rowid();")
}

# precmd runs when the prompt comes back, so we can store exit code and duration.
_awa_precmd() {
  local code=$?
  [[ -n $_AWA_ROW ]] || return
  local -i ms=$(( (EPOCHREALTIME - _AWA_START) * 1000 ))
  _awa_sql "UPDATE commands SET exit_code = $code, duration_ms = $ms WHERE id = $_AWA_ROW;" &!
  _AWA_ROW=""
}

# --- suggestions for async-ghost ---------------------------------------------
# Prints the best past command that starts with $1, or nothing.
# Ranking: same directory first, then most used, then most recent.
# Only commands that succeeded at least once are suggested.
_awa_history_suggest() {
  local buf=$1
  [[ -n $buf && -s $AWA_DB ]] || return 1
  local like=${buf//\\/\\\\}; like=${like//\%/\\%}; like=${like//_/\\_}
  local hit
  hit=$(_awa_sql "
    SELECT command FROM commands
    WHERE command LIKE $(_awa_sql_quote "$like")||'%' ESCAPE '\\'
      AND substr(command, 1, $#buf) = $(_awa_sql_quote "$buf")
      AND command <> $(_awa_sql_quote "$buf")
    GROUP BY command
    HAVING SUM(exit_code = 0) > 0
    ORDER BY MAX(cwd = $(_awa_sql_quote "$PWD")) DESC, COUNT(*) DESC, MAX(id) DESC
    LIMIT 1;")
  [[ -n $hit ]] || return 1
  print -r -- "$hit"$'\t'"from your history"
}

# --- user commands -------------------------------------------------------------
awa-history() {
  local n=${1:-10}
  [[ $n == <-> ]] || { print -u2 "usage: awa-history [count]"; return 1; }
  _awa_sql -column -header "
    SELECT datetime(created_at, 'unixepoch', 'localtime') AS ran_at,
           exit_code AS code, command
    FROM (SELECT * FROM commands ORDER BY id DESC LIMIT $n) ORDER BY id;"
}

awa-history-max() {
  [[ $1 == <-> && $1 -gt 0 ]] || {
    print "max_history = $(_awa_sql "SELECT value FROM settings WHERE key='max_history';")"
    print "usage: awa-history-max <count>"
    return 1
  }
  _awa_sql "UPDATE settings SET value = '$1' WHERE key = 'max_history';
            DELETE FROM commands WHERE id NOT IN (SELECT id FROM commands ORDER BY id DESC LIMIT $1);"
  print "awa: keeping the newest $1 commands"
}

# Works whether or not AWA is on, and always asks first (SRS 2.1.2.4, 2.1.2.6).
awa-clear() {
  [[ -s $AWA_DB ]] || { print "awa: nothing to clear"; return 0; }
  local count reply
  count=$(_awa_sql "SELECT COUNT(*) FROM commands;")
  read -q "reply?awa: delete all $count saved commands and explanations? [y/N] "
  print
  [[ $reply == y ]] || { print "awa: cancelled"; return 1; }
  _awa_sql "DELETE FROM commands; DELETE FROM explanations; DELETE FROM file_cache; VACUUM;"
  print "awa: history cleared"
}

# --- start ---------------------------------------------------------------------
if _awa_db_init; then
  autoload -Uz add-zsh-hook
  add-zsh-hook preexec _awa_preexec
  add-zsh-hook precmd  _awa_precmd
fi
