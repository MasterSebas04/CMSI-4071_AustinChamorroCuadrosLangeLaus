# tests/test_history.zsh
# Tests for awa-history.plugin.zsh: creating the database, recording commands,
# and the awa-history / awa-history-max / awa-clear commands.
# (Suggestions and importing are in test_suggestions.zsh.)

source ${0:A:h}/lib.zsh
T=${T:A}                                   # one spelling of the path, so it matches $PWD
source "$AWA_CODE/awa-history.plugin.zsh" >/dev/null
zmodload zsh/zselect

hooks="${(M)preexec_functions:#_awa_preexec} ${(M)precmd_functions:#_awa_precmd}"
# zsh also runs these hooks for every line of a script like this one, which would
# interfere with calling them by hand below.
add-zsh-hook -d preexec _awa_preexec; add-zsh-hook -d precmd _awa_precmd

sql()   { _awa_sql "$1" }
reset() { sql "DELETE FROM commands; DELETE FROM explanations; UPDATE settings SET value='1000' WHERE key='max_history';" }
seed()  { sql "INSERT INTO commands (command, cwd, exit_code) VALUES ($(_awa_sql_quote "$1"), '', ${2:-0});" }
# The exit code is saved in the background, so give it a moment.
wait_sql() { local i; for i in {1..60}; do [[ $(sql "$1") == "$2" ]] && break; zselect -t 5; done; sql "$1" }

# --- the database ----------------------------------------------------------------
section "creating the database"
check "the file is created on load"            yes "$(yes_if test -s $AWA_DB)"
check "it's inside AWA_DIR"                    "$AWA_DIR/awa.db" "$AWA_DB"
check "every table exists" "commands explanations file_cache settings" \
      "$(sql "SELECT group_concat(name, ' ') FROM (SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite%' ORDER BY name);")"
check "keeps 1000 commands by default"         1000 "$(sql "SELECT value FROM settings WHERE key='max_history';")"
check "starts turned on"                       1 "$(sql "SELECT value FROM settings WHERE key='enabled';")"

seed "echo keep me"
sql "UPDATE settings SET value='77' WHERE key='max_history';"
_awa_db_init
check "loading again keeps saved commands"     1 "$(sql "SELECT COUNT(*) FROM commands;")"
check "loading again keeps settings"           77 "$(sql "SELECT value FROM settings WHERE key='max_history';")"
reset

# A database from before the session column existed.
(
  AWA_DB=$T/old.db
  sqlite3 $AWA_DB "CREATE TABLE commands (id INTEGER PRIMARY KEY AUTOINCREMENT, command TEXT NOT NULL,
      cwd TEXT NOT NULL, exit_code INTEGER, duration_ms INTEGER, created_at INTEGER NOT NULL DEFAULT 0);
      INSERT INTO commands (command, cwd) VALUES ('old one', '/');"
  _awa_db_init; _awa_db_init
)
check "an old database gets the session column, once" 1 \
      "$(sqlite3 $T/old.db "SELECT COUNT(*) FROM pragma_table_info('commands') WHERE name='session';")"
check "and keeps its commands"                 "old one" "$(sqlite3 $T/old.db "SELECT command FROM commands;")"

out=$(AWA_SCHEMA=$T/nope.sql; _awa_db_init 2>&1); rc=$?
check "missing schema: says so and fails"      "1 awa-history: missing $T/nope.sql" "$rc $out"
out=$(path=($T/empty); hash -r; AWA_DIR=$AWA_DIR; _awa_db_init 2>&1); rc=$?
check "no sqlite3: says so and fails"          "1 awa-history: sqlite3 not found, history disabled" "$rc $out"

# --- SQL quoting -------------------------------------------------------------------
section "SQL quoting (_awa_sql_quote)"
check "plain text"                             "'ls'" "$(_awa_sql_quote ls)"
check "apostrophes are doubled"                "'it''s'" "$(_awa_sql_quote "it's")"
check "empty text"                             "''" "$(_awa_sql_quote "")"
nasty="x'); DROP TABLE commands; --"
seed "$nasty"
check "a command can't run as SQL"             "$nasty" "$(sql "SELECT command FROM commands;")"
reset

# --- recording commands --------------------------------------------------------------
section "recording (preexec and precmd)"
check "both hooks are installed"               "_awa_preexec _awa_precmd" "$hooks"
mkdir -p "$T/it's here"; cd "$T/it's here"
_awa_preexec "make test"$'\n'
check "saved before it runs, without the newline" "make test" "$(sql "SELECT command FROM commands;")"
check "with the folder"                        "$T/it's here" "$(sql "SELECT cwd FROM commands;")"
check "and which terminal"                     "$AWA_SESSION" "$(sql "SELECT session FROM commands;")"
check "no exit code until it finishes"         "none" "$(sql "SELECT ifnull(exit_code, 'none') FROM commands;")"
zselect -t 20
(exit 3); _awa_precmd
check "the exit code is added afterwards"      3 "$(wait_sql "SELECT exit_code FROM commands;" 3)"
ms=$(sql "SELECT duration_ms FROM commands;")
check "and how long it took (about 200 ms)"    yes "$(yes_if test "$ms" -ge 190 -a "$ms" -lt 5000)"
(exit 9); _awa_precmd; zselect -t 30
check "an empty Enter doesn't change the last command" 3 "$(sql "SELECT exit_code FROM commands;")"
cd $T

reset
_awa_preexec " secret --token x"; _awa_preexec ""; _awa_preexec $'\n'
check "space-prefixed and blank lines aren't saved" 0 "$(sql "SELECT COUNT(*) FROM commands;")"
_awa_preexec $'for i in 1 2; do\n  echo $i\ndone'
check "a multi-line command is one row"        $'for i in 1 2; do\n  echo $i\ndone' "$(sql "SELECT command FROM commands;")"

reset
for c in "git add ." "git commit" "git add ."; do _awa_preexec "$c"; true; _awa_precmd; wait_sql "SELECT COUNT(*) FROM commands WHERE exit_code IS NULL;" 0 >/dev/null; done
check "after a command, what usually follows it is loaded" "git commit" "${(j:|:)_AWA_NEXT}"
_AWA_NEXT=()

# --- keeping only the newest -----------------------------------------------------------
section "awa-history-max"
reset
for i in {1..6}; do seed "echo $i"; done
all() { sql "SELECT group_concat(command, '|') FROM (SELECT command FROM commands ORDER BY id);" }
check "confirms the new limit"                 "awa: keeping the newest 3 commands" "$(awa-history-max 3)"
check "older commands are deleted right away"  "echo 4|echo 5|echo 6" "$(all)"
seed "echo 7"
check "and as new ones come in"                "echo 5|echo 6|echo 7" "$(all)"
out=$(awa-history-max); rc=$?
check "no number: shows the limit and usage"   "1 max_history = 3|usage: awa-history-max <count>" "$rc ${out//$'\n'/|}"
for bad in 0 -5 abc 2.5 "1; DROP TABLE commands"; do
  awa-history-max "$bad" >/dev/null; check "refuses '$bad'" 1 $?
done
check "a refused value changes nothing"        "3 echo 5|echo 6|echo 7" "$(sql "SELECT value FROM settings WHERE key='max_history';") $(all)"

# --- showing history ---------------------------------------------------------------------
section "awa-history"
reset
for i in {1..12}; do seed "echo number-$i" $(( i == 12 ? 4 : 0 )); done
shown() { awa-history "$@" | grep -o 'number-[0-9]*' | paste -sd' ' - }
check "shows the last 10 by default, oldest first" \
      "number-3 number-4 number-5 number-6 number-7 number-8 number-9 number-10 number-11 number-12" "$(shown)"
check "or as many as asked"                    "number-11 number-12" "$(shown 2)"
check "with column names"                      "ran_at code command" "${(j: :)${=$(awa-history 1 | head -1)}}"
check "and the exit code"                      4 "$(awa-history 1 | tail -1 | awk '{print $3}')"
out=$(awa-history abc 2>&1); rc=$?
check "not a number: usage"                    "1 usage: awa-history [count]" "$rc $out"

section "command_frequency (the view)"
reset
seed ls; seed ls; seed ls 1; seed pwd
check "counts uses and successes" "ls 3 2|pwd 1 1" \
      "$(sql "SELECT group_concat(command||' '||uses||' '||successes, '|') FROM (SELECT * FROM command_frequency ORDER BY uses DESC);")"

section "awa-clear"     # (answering its question is in test_interactive.zsh)
check "no database: nothing to clear"          "awa: nothing to clear" "$(AWA_DB=$T/none.db; awa-clear)"

# --- which history lines are worth importing ------------------------------------------------
section "does it run here? (_awa_runs_something)"
alias t-alias=ls; t-func() { : }
print '#!/bin/sh' > $T/tool; chmod +x $T/tool
for line in "ls -la" "cd /tmp" "t-alias x" "t-func x" "while true; do ls; done" "A=1 B=2 ls" "A=1" \
            "sudo ls" "sudo -u root nope-xyz" "sudo" "time nohup ls" "$T/tool arg" "./anything" "'ls' -l"; do
  check "yes: $line"                           yes "$(yes_if _awa_runs_something "$line")"
done
for line in "nope-xyz" "A=1 nope-xyz" "sudo nope-xyz" "time env nope-xyz" "$T/not-there" "$T" "2+2=4"; do
  check "no: $line"                            no "$(yes_if _awa_runs_something "$line")"
done

section "importing: the remaining cases"
reset
print -r -- $'ls -1\nls -2\n\n   \nls -3' > $T/h
check "uses \$HISTFILE when no file is given"  "awa: imported 3 commands from $T/h" "$(HISTFILE=$T/h; awa-import)"
check "remembers that it was done"             1 "$(sql "SELECT value FROM settings WHERE key='history_imported';")"
sql "UPDATE settings SET value='junk' WHERE key='max_history';"
check "a broken limit falls back to 1000"      "awa: imported 3 commands from $T/h" "$(awa-import $T/h)"
reset
: > $T/empty-history
check "an empty file imports nothing"          "awa: imported 0 commands from $T/empty-history" "$(awa-import $T/empty-history)"

# --- the shared-part rule, one step at a time -------------------------------------------------
section "agreeing on the next piece (_awa_majority_piece)"
# piece PREFIX MODE RUNS:COMMAND...  ->  "next piece / commands that are left"
piece() {
  local prefix=$1 mode=$2 REPLY; shift 2
  local -a cmds=("${@#*:}") runs=("${@%%:*}")
  _awa_majority_piece "$prefix" $mode && print -r -- "[$REPLY] ${(j:,:)cmds}" || print none
}
check "everyone agrees"                        "[add] git add a,git add b" "$(piece "git " word "1:git add a" "1:git add b")"
check "exactly 2/3 is enough; the odd one is dropped" "[add] git add a" "$(piece "git " word "2:git add a" "1:git log")"
check "less than 2/3 isn't"                    none "$(piece "git " word "3:git add a" "2:git log")"
check "the next character, when it's a space"  "[ ] git add,git log" "$(piece "git" sep "1:git add" "1:git log")"
check "a longer word is a different word"      "[-S] p -S a,p -S b" "$(piece "p " word "1:p -S a" "1:p -S b" "1:p -Syu")"
check "stops when most commands end here"      none "$(piece "ls" sep "5:ls" "1:ls -l")"

summary
