# tests/test_interactive.zsh
# End-to-end tests for everything besides ghost text (that's test_terminal.zsh):
# the Ctrl-X e key, recording and importing history, awa-clear's question,
# keycatch, awa.plugin.zsh and awa-shell. Types into a real zsh; see pty.zsh.

source ${0:A:h}/lib.zsh
source ${0:A:h}/pty.zsh
T=${T:A}
export HOME=$T/home AWA_DIR=$T/awa          # nothing here may touch your real home folder
mkdir -p $HOME $T/bin
export PATH=$T/bin:$PATH
DB=$AWA_DIR/awa.db
sql() { sqlite3 -batch -cmd '.timeout 500' $DB "$1" }
sql_is() { [[ $(sql "$1" 2>/dev/null) == "$2" ]] }

# A fake model: answers everything except commands containing "unknown".
print -r -- '#!/bin/sh
case "$2" in *unknown*) exit 1;; esac
echo "fake answer for $2"' > $T/bin/awa-client
chmod +x $T/bin/awa-client

plugin() { print -r -- "source ${(q)AWA_CODE}/$1.plugin.zsh" }
CTRL_XE="${CTRL_X}e"

# --- Ctrl-X e ------------------------------------------------------------------------
section "Ctrl-X e explains the command on the line"
pty_start "$(plugin awa-history); $(plugin awa-explain)"
press() { forget; keys "$1$CTRL_XE" }        # type $1, then press the key
clear_line() { keys "$CTRL_U"; quiet 0.2 }

press "pwd"
sees "built-in answer" "# print the full path of the directory you are in   [rule "
clear_line
press "du -sh x"
sees "model answer" "# fake answer for du -sh x   [model awa-explain "
keys "$CTRL_XE"
sees "pressed again: the saved answer" "# fake answer for du -sh x   [saved "
clear_line
press "rm -rf build"
sees "destructive commands get the warning" "!! DESTRUCTIVE !! # fake answer for rm -rf build"
clear_line
press "unknown"
sees "no answer: says why" "AWA: no answer: is Ollama running, with the awa-explain model?"
clear_line
press "   "; quiet 0.5
check "an empty line does nothing"             no "$(yes_if on_screen "AWA")"
clear_line
press "touch $T/oops"; wait_for "fake answer for touch"
check "the command isn't run"                  no "$(yes_if test -e $T/oops)"
run ""
check "Enter then runs it, unchanged"          "touch $T/oops" "$(last)"

# With ghost text showing, the whole suggestion is explained.
run "GHOST_SUGGESTION='ls -la'"
press "ls -"
sees "a suggestion is explained, its part in { }" "ls -{la}"
sees "using the full command" "# list every file here, including hidden ones, with details"
clear_line
run "GHOST_SUGGESTION='git log'"
press "pwd"
sees "a suggestion for something else is ignored" "# print the full path"
clear_line

# --- recording ---------------------------------------------------------------------------
section "commands are saved as you run them"
run "awa-history-max 1000"; sql "DELETE FROM commands;"
run "true recorded"; run "(exit 7)"; run " true private"; run "cd /"; run "true in-root"
check "in order, without the private one"      "true recorded|(exit 7)|cd /|true in-root" \
      "$(sql "SELECT group_concat(command, '|') FROM (SELECT command FROM commands ORDER BY id);")"
wait_until 5 sql_is "SELECT COUNT(*) FROM commands WHERE exit_code IS NULL;" 0
check "with their exit codes"                  "0|7|0|0" "$(sql "SELECT group_concat(exit_code, '|') FROM (SELECT exit_code FROM commands ORDER BY id);")"
check "and folders"                            "/" "$(sql "SELECT cwd FROM commands WHERE command='true in-root';")"
check "all from one terminal"                  1 "$(sql "SELECT COUNT(DISTINCT session) FROM commands;")"

section "awa-clear asks first"
sql "INSERT INTO file_cache (dir, name, is_dir) VALUES ('/', 'x', 0);"
left() { sql "SELECT (SELECT COUNT(*) FROM commands) > 0, (SELECT COUNT(*) FROM explanations) > 0, (SELECT COUNT(*) FROM file_cache) > 0;" }
forget; keys "awa-clear$ENTER"
sees "shows how many will be deleted" "awa: delete all 5 saved commands and explanations? [y/N]"
keys n
sees "n: cancelled" "awa: cancelled"
check "nothing was deleted"                    "1|1|1" "$(left)"
forget; keys "awa-clear$ENTER"; wait_for "[y/N]"; keys y
sees "y: cleared" "awa: history cleared"
check "commands, explanations and file cache are gone" "0|0|0" "$(left)"
check "settings stay"                          1000 "$(sql "SELECT value FROM settings WHERE key='max_history';")"
pty_stop

# --- importing on the first start ------------------------------------------------------------
section "the first start imports your zsh history"
print -r -- $'ls -imported\nlater-function x\nno-such-program-xyz' > $T/old_history
first='HISTFILE='${(q)T}'/old_history; AWA_IMPORT_HISTORY=1'
rm -rf $AWA_DIR
pty_start "$first; $(plugin awa-history); later-function() { : }"
sees "says what it did" "awa: imported 2 commands from $T/old_history (skipped 1 "
check "functions defined after the plugin count" "ls -imported|later-function x" "$(sql "SELECT group_concat(command, '|') FROM (SELECT command FROM commands WHERE cwd='' ORDER BY id);")"
forget; run "true"; run "true"
check "and doesn't import again at the next prompts" no "$(yes_if on_screen "awa: imported")"
pty_stop
pty_start "$first; $(plugin awa-history)"; quiet 0.5
check "the second start doesn't"               no "$(yes_if on_screen "awa: imported")"
pty_stop
rm -rf $AWA_DIR
pty_start "$first; AWA_IMPORT_HISTORY=0; $(plugin awa-history)"; quiet 0.5
check "AWA_IMPORT_HISTORY=0 turns it off"      no "$(yes_if on_screen "awa: imported")"
pty_stop

# --- keycatch -----------------------------------------------------------------------------------
section "keycatch"
export KEYCATCH_LOG=$T/new/folder/keys.log
pty_start "$(plugin keycatch); $(plugin keycatch)"     # twice, as `source ~/.zshrc` would
check "says it's on, and where the log is"     yes "$(yes_if on_screen "keycatch: on  ->  $KEYCATCH_LOG")"
check "the log's folder is made"               yes "$(yes_if test -d $T/new/folder)"
run "true xy$BACKSPACE"
check "typing still works, even loaded twice"  "true x" "$(last)"
check "logs each key once, with Backspace and Enter" "t r u e \\  x y \$'\\177' \$'\\r'" "$(cut -f2 $KEYCATCH_LOG | paste -sd' ' -)"
check "every line is a time, a tab, a key"     0 "$(grep -cvE $'^[0-9]{10}\t.' $KEYCATCH_LOG)"
run "keycatch-off"; : >| $KEYCATCH_LOG
run "true off"
check "keycatch-off stops logging"             0 "$(wc -l < $KEYCATCH_LOG | tr -d ' ')"
run "keycatch-on"; run "true"
check "keycatch-on starts it again"            "t r u e \$'\\r'" "$(cut -f2 $KEYCATCH_LOG | paste -sd' ' -)"
pty_stop

# --- loading everything ----------------------------------------------------------------------------
section "awa.plugin.zsh loads every plugin"
pty_start "cd /; source ${(q)AWA_CODE}/awa.plugin.zsh"
check "without errors"                         no "$(yes_if eval 'on_screen "no such file" || on_screen "not found" || on_screen "rror"')"
run "print -r -- \${(k)functions[(I)awa-history|awa-explain|awa-diagnostics|_ghost_fetch|keycatch-on]} | wc -w | tr -d ' ' >| $T/out"
check "all five are there"                     5 "$(<$T/out)"
run "bindkey '^Xe' >| $T/out; bindkey '^[[C' >> $T/out"
check "both keys are set"                      '"^Xe" _awa_explain_widget|"^[[C" _ghost_accept' "$(paste -sd'|' - < $T/out)"
run "print \${(M)precmd_functions:#_awa_precmd} \${(M)preexec_functions:#_awa_preexec} >| $T/out"
check "history is recording"                   "_awa_precmd _awa_preexec" "$(<$T/out)"
run "true together"
forget; keys "true t"
sees "ghost text suggests the command just run" "ogether"
keys "$RIGHT"; quiet 0.3; run ""
check "Right arrow accepts it"                 "true together" "$(last)"
pty_stop

section "awa-shell"
mkdir -p $HOME/.cache $HOME/.cargo/bin
print -r -- "print MY-OWN-ZSHRC" > $HOME/.zshrc
export AWA_IMPORT_HISTORY=0
pty_spawn "cd ${(q)HOME} && env -u ZDOTDIR TERM=xterm ${(q)AWA_CODE}/awa-shell"
sees "opens with its own prompt" "awa ~ %" 15
check "doesn't read your .zshrc"               no "$(yes_if on_screen MY-OWN-ZSHRC)"
keys "print -r -- \"[\${+functions[_awa_explain_widget]}\${+functions[_ghost_fetch]}] [\${ZDOTDIR-unset}] [\$path[1]]\" >| $T/out; print DO''NE$ENTER"
wait_for DONE
check "has the plugins, ~/.cargo/bin, and a normal ZDOTDIR" "[11] [unset] [$HOME/.cargo/bin]" "$(<$T/out)"
forget; keys "exit$ENTER"
shell_gone() { ! zpty -t sh }
wait_until 5 shell_gone; check "exit leaves it" 0 $?
pty_stop

summary
