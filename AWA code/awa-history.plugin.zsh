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
#   awa-import [file]        import a zsh history file (done once automatically)
#
# Requires the sqlite3 command-line tool (preinstalled on macOS).

typeset -g AWA_DIR="${AWA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/awa}"
typeset -g AWA_DB="$AWA_DIR/awa.db"
typeset -g AWA_SCHEMA="${${(%):-%x}:A:h}/db/schema.sql"

zmodload zsh/datetime 2>/dev/null   # $EPOCHREALTIME for command timing

# Names this terminal, so two open terminals' commands don't get mixed up.
# The shell's process id plus its start time (process ids get reused).
typeset -g AWA_SESSION="$$-$EPOCHSECONDS"
zmodload zsh/parameter 2>/dev/null  # $commands, $aliases, $reswords, $history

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
  _awa_sql < "$AWA_SCHEMA" >/dev/null || return 1

  # Databases made before the session column: CREATE TABLE IF NOT EXISTS
  # skips a table that already exists, so add the column here, once.
  if [[ -z $(_awa_sql "SELECT 1 FROM pragma_table_info('commands') WHERE name = 'session';") ]]; then
    _awa_sql "ALTER TABLE commands ADD COLUMN session TEXT;"
  fi
}

# --- record each command ------------------------------------------------------
typeset -g _AWA_ROW="" _AWA_START="" _AWA_CMD=""
typeset -ga _AWA_NEXT=()     # what you usually run after your last command, most used first

# preexec runs right after Enter, before the command starts (SRS 2.1.2.2).
_awa_preexec() {
  local cmd=${1%%$'\n'}
  _AWA_ROW="" _AWA_START=$EPOCHREALTIME
  [[ -z ${cmd//[[:space:]]/} || $cmd == ' '* ]] && return   # skip blank / space-prefixed (private) lines
  [[ $cmd == *'#'* ]] && cmd=${(j: :)${(Z:C:)cmd}}       # drop a "# comment": "ls  # note" -> "ls"
  [[ -n $cmd ]] || return                                 # the whole line was a comment
  _AWA_CMD=$cmd
  _AWA_ROW=$(_awa_sql "INSERT INTO commands (command, cwd, session)
    VALUES ($(_awa_sql_quote "$cmd"), $(_awa_sql_quote "$PWD"), $(_awa_sql_quote "$AWA_SESSION"));
    SELECT last_insert_rowid();")
}

# precmd runs when the prompt comes back, so we can store exit code and duration.
_awa_precmd() {
  local code=$?
  [[ -n $_AWA_ROW ]] || return
  local -i ms=$(( (EPOCHREALTIME - _AWA_START) * 1000 ))
  _awa_sql "UPDATE commands SET exit_code = $code, duration_ms = $ms WHERE id = $_AWA_ROW;" &!
  _awa_load_next "$_AWA_CMD"
  _AWA_ROW=""
}

# Fill _AWA_NEXT with the commands that came right after $1 in the same
# terminal, most often first, then most recent. Only ones that succeeded at
# least once. Runs once per command, so typing never waits on the database.
_awa_load_next() {
  local RS=$'\x1e' out
  out=$(_awa_sql -newline $RS "
    WITH seq AS (
      SELECT command,
             LEAD(command)   OVER w AS next_cmd,
             LEAD(exit_code) OVER w AS next_code,
             LEAD(id)        OVER w AS next_id
      FROM commands
      WINDOW w AS (PARTITION BY session ORDER BY id)
    )
    SELECT next_cmd FROM seq
    WHERE command = $(_awa_sql_quote "$1") AND next_cmd IS NOT NULL
    GROUP BY next_cmd
    HAVING SUM(next_code = 0) > 0
    ORDER BY COUNT(*) DESC, MAX(next_id) DESC
    LIMIT 50;")
  _AWA_NEXT=("${(@ps:$RS:)out}")
  _AWA_NEXT=(${_AWA_NEXT:#})     # drop the empty piece after the last RS
}

# --- suggestions for async-ghost ---------------------------------------------
# Prints the suggested command for what's typed in $1, or nothing. (async-ghost
# adds the description: what the suggestion's flags do.)
# Only commands that succeeded at least once are considered. They're ranked:
# run in this directory, then most used, then most recent.
#
# A whole command is suggested only when it clearly beats the rest: it's the
# only match, or the only one run in this directory, or it was run at least
# twice as often as the runner-up. Otherwise the matches are a toss-up (e.g.
# `sudo pac` -> many different `sudo pacman -S <package>`), so only the part
# they all share is suggested, cut at a space or / so it never ends mid-word:
# `sudo pac` -> `sudo pacman -S `, and you type the rest.
_awa_history_suggest() {
  local buf=$1
  [[ -n $buf && -s $AWA_DB ]] || return 1
  # First: what you usually run after your last command (_awa_load_next).
  # The ghost-text backend is a copy of this shell, so it sees _AWA_NEXT
  # without asking the database. "$buf"* in quotes = starts with, exactly.
  local next
  for next in "${_AWA_NEXT[@]}"; do
    if [[ $next == "$buf"* && $next != "$buf" ]]; then
      print -r -- "$next"
      return 0
    fi
  done
  local like=${buf//\\/\\\\}; like=${like//\%/\\%}; like=${like//_/\\_}
  # Rows "here<US>runs<US>command<RS>"; unit/record separators, because
  # commands can contain newlines and |.
  local US=$'\x1f' RS=$'\x1e' out
  out=$(_awa_sql -separator $US -newline $RS "
    SELECT SUM(cwd = $(_awa_sql_quote "$PWD")), COUNT(*), command FROM commands
    WHERE command LIKE $(_awa_sql_quote "$like")||'%' ESCAPE '\\'
      AND substr(command, 1, $#buf) = $(_awa_sql_quote "$buf")
      AND command <> $(_awa_sql_quote "$buf")
    GROUP BY command
    HAVING SUM(exit_code = 0) > 0
    ORDER BY 1 DESC, 2 DESC, MAX(id) DESC
    LIMIT 200;")
  local -a rows=("${(@ps:$RS:)out}")
  rows=(${rows:#})                              # drop the empty piece after the last RS
  (( $#rows )) || return 1

  local -a top=("${(@ps:$US:)rows[1]}")         # (here runs command)
  local -a second=("${(@ps:$US:)rows[2]}")      # empty if there's only one match
  local -i h1=${top[1]} n1=${top[2]} h2=${second[1]:-0} n2=${second[2]:-0}
  if (( $#rows == 1 ||
        (h1 > 0 && (h2 == 0 || h1 >= 2 * h2)) ||
        (h1 == 0 && n1 >= 2 && n1 >= 2 * n2) )); then
    print -r -- "${top[3]}"
    return 0
  fi

  # Toss-up: grow the suggestion one piece at a time (a piece ends at a space
  # or /) for as long as at least 2/3 of the remaining matches, weighted by
  # how often each was run, agree on the next piece. Majority rather than
  # all, so a couple of odd commands (`sudo pacman-mirrors`) don't block it.
  local row shared=$buf REPLY
  local -a cmds=() runs=()
  for row in $rows; do
    cmds+=("${row#*$US*$US}")                   # strip "here<US>runs<US>"
    runs+=(${${row#*$US}%%$US*})
  done
  # Alternate: a word (up to the next space or /), then the space or / itself.
  local -i step
  local mode=word
  for (( step = 0; step < 100; step++ )); do
    _awa_majority_piece "$shared" $mode || break
    shared+=$REPLY
    [[ $mode == word ]] && mode=sep || mode=word
  done
  # Only worth showing if it adds something beyond spaces.
  (( $#shared > $#buf )) && [[ -n ${${shared#"$buf"}//[[:space:]]/} ]] || return 1
  print -r -- "$shared"
}

# Helper for the above; works on its caller's cmds and runs arrays. Looks at
# what comes after $1 in each command: the next word ($2 = word) or the next
# character ($2 = sep). If one choice holds at least 2/3 of the run weight, it
# goes in $REPLY, cmds/runs are narrowed to the commands that agree, and it
# returns 0. A command that ends right there votes for stopping.
_awa_majority_piece() {
  local prefix=$1 mode=$2 piece
  local -a pieces=() weights=()
  local -i i j total=0 best=0 besti=0
  for (( i = 1; i <= $#cmds; i++ )); do
    piece=${cmds[i]:$#prefix}
    if [[ -z $piece ]]; then piece=$'\x1e'                   # ends here
    elif [[ $mode == word ]]; then piece=${piece%%[ /]*}
    else piece=${piece[1]}; [[ $piece == [\ /] ]] || piece=$'\x1e'
    fi
    j=${pieces[(ie)$piece]}                    # exact match, no pattern chars
    (( j > $#pieces )) && { pieces+=("$piece"); weights+=(0); }
    (( weights[j] += runs[i], total += runs[i] ))
  done
  for (( j = 1; j <= $#pieces; j++ )); do
    (( weights[j] > best )) && { best=${weights[j]}; besti=$j; }
  done
  REPLY=${pieces[besti]}
  (( best * 3 >= total * 2 )) && [[ $REPLY != $'\x1e' ]] || return 1
  local -a keep=() krun=()
  for (( i = 1; i <= $#cmds; i++ )); do
    [[ ${cmds[i]} == "$prefix$REPLY"* ]] || continue
    # in word mode, the word must end there (not just start the same)
    [[ $mode == sep || ${cmds[i]:$(( $#prefix + $#REPLY )):1} == ([\ /]|) ]] || continue
    keep+=("${cmds[i]}"); krun+=(${runs[i]})
  done
  cmds=("${keep[@]}"); runs=($krun)
}

# --- import your existing zsh history ------------------------------------------
# Does command line $1 start with something that runs on this machine? The
# history file doesn't record exit codes, so this is how typos (`gti status`,
# `sl`) and since-uninstalled programs are kept out of suggestions. Known:
# a program on $PATH, an alias, a function, a builtin, or a keyword (for, if..).
# Leading VAR=value words are skipped, and after a wrapper like sudo the
# wrapped program is checked too (`sudo gti` is a typo; `sudo -u root ls`
# isn't checked further, since we can't tell which words are option values).
_awa_runs_something() {
  local -a words=(${(z)1})
  local -i i=1
  local w
  while (( i <= $#words )); do
    w=${words[i]}
    if [[ $w == [[:alpha:]_]*=* && ${w%%=*} != *[^[:alnum:]_]* ]]; then
      (( i++ )); continue                               # FOO=bar
    fi
    case $w in
      (sudo|doas|time|nohup|nice|command|builtin|exec|noglob|env)
        [[ ${words[i+1]} == (|-*) ]] && return 0          # options: stop checking
        (( i++ )); continue ;;
    esac
    break
  done
  w=${words[i]}
  [[ -z $w ]] && return 0                                # only assignments
  w=${(Q)w}                                              # 'quoted' -> quoted
  (( $+commands[$w] || $+aliases[$w] || $+functions[$w] ||
     $+builtins[$w] || ${reswords[(Ie)$w]} )) && return 0
  case $w in
    ([/~]*) [[ -x ${~w} && ! -d ${~w} ]] ;;              # /usr/bin/x, ~/bin/x: must exist
    (*/*)   return 0 ;;                                  # ./script: relative, can't check
    (*)     return 1 ;;
  esac
}

# So suggestions work from day one instead of only after AWA has watched you for
# a while. Reads the file with zsh's own `fc`, which understands every format
# zsh writes (timestamps, multi-line commands, special characters).
# Imported rows are marked with cwd = '' (directory unknown) and exit_code = 0
# (the file doesn't record failures). Importing again replaces them, so running
# it twice doesn't double-count anything.
_awa_history_import() {
  local file=${1:-${HISTFILE:-$HOME/.zsh_history}}
  [[ -r $file ]] || { print -u2 "awa: can't read $file"; return 1; }
  local -i max=$(_awa_sql "SELECT value FROM settings WHERE key = 'max_history';")
  (( max > 0 )) || max=1000

  fc -pa "$file" 1000000 0        # load the file as a temporary history; popped on return
  # Event numbers. The newest entry is zsh's "current" event: it's left out of
  # the key list but readable as $history[$HISTCMD], so add it back.
  local -a nums=(${(k)history})
  [[ -n ${history[$HISTCMD]} ]] && nums+=($HISTCMD)
  nums=(${(onu)nums})             # numeric order, oldest first, no repeats
  (( $#nums > max )) && nums=(${nums[-max,-1]})   # only the newest max_history fit anyway
  local n cmd sql="BEGIN; DELETE FROM commands WHERE cwd = '';"
  local -i count=0 skipped=0
  for n in $nums; do
    cmd=${history[$n]}
    # Some entries keep a trailing newline (lines saved with a final "\").
    while [[ $cmd == *[[:space:]] ]]; do cmd=${cmd%?}; done
    [[ -z ${cmd//[[:space:]]/} || $cmd == ' '* ]] && continue   # blank / private
    _awa_runs_something "$cmd" || { (( skipped++ )); continue; }   # typo / not installed
    sql+="INSERT INTO commands (command, cwd, exit_code) VALUES ($(_awa_sql_quote "$cmd"), '', 0);"
    (( count++ ))
  done
  sql+="INSERT OR REPLACE INTO settings (key, value) VALUES ('history_imported', '1'); COMMIT;"
  print -r -- "$sql" | _awa_sql || return 1
  local note=""
  (( skipped )) && note=" (skipped $skipped that don't run here: typos or programs not installed)"
  print -r -- "awa: imported $count commands from $file$note"
}

# --- user commands -------------------------------------------------------------
# awa-import [file]   import a zsh history file (default: $HISTFILE or ~/.zsh_history)
awa-import() { _awa_history_import "$@"; }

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
  # First interactive start: import the existing zsh history once.
  # Set AWA_IMPORT_HISTORY=0 to skip (the tests do). It runs just before the
  # first prompt rather than now, so every plugin, alias and function from
  # .zshrc is defined by then and their commands aren't skipped as unknown.
  if [[ -o interactive && ${AWA_IMPORT_HISTORY:-1} != 0 &&
        -z $(_awa_sql "SELECT 1 FROM settings WHERE key = 'history_imported';") ]]; then
    _awa_first_import() {
      add-zsh-hook -d precmd _awa_first_import         # once only
      _awa_history_import
    }
    add-zsh-hook precmd _awa_first_import
  fi
fi
