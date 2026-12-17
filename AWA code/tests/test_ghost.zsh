# tests/test_ghost.zsh
# Ghost text in a real terminal, from typing to accepting. test_terminal.zsh covers
# this too, but waits fixed times, which doesn't work on macOS. These use pty.zsh and a
# made-up suggestion source, so they run the same everywhere.

source ${0:A:h}/lib.zsh
source ${0:A:h}/pty.zsh
T=${T:A}
export HOME=$T/home; mkdir -p $HOME
CTRL_W=$'\x17' CTRL_A=$'\x01' UP=$'\e[A' LEFT=$'\e[D'

# Suggests "true one two" for anything it starts with, described in two lines.
# Commands containing "slow" take a second.
backend='_ghost_backend() {
  local buf; IFS= read -r buf
  [[ $buf == *slow* ]] && { sleep 1; print -r -- "$buf-late"$'"'\\\\t'"'"late"; return; }
  [[ $buf == "echo done" ]] && { print -r -- "$buf"$'"'\\\\t'"'"only a description"; return; }
  [[ "true one two" == "$buf"* ]] && print -r -- "true one two"$'"'\\\\t'"'"first line${GHOST_DESC_SEP}second line"
}'
backend=${backend//\\\\/\\}
load="source ${(q)AWA_CODE}/async-ghost.plugin.zsh; $backend"
clear_line() { keys "$CTRL_U"; quiet 0.2; forget }
# suggest  ->  type "tr" and wait until the suggestion shows
suggest() { forget; keys "tr"; wait_for "second line" }

section "drawing"
pty_start "$load"
check "says it loaded"                         yes "$(yes_if on_screen "async-ghost: loaded.")"
forget; keys "t"; quiet 0.5
check "one character: no suggestion yet"       no "$(yes_if on_screen "true one two")"
keys "r"
sees  "two characters: the rest appears"       "ue one two"
sees  "each part of the description on its own line" "# first line"
sees  "  (second line)"                        "# second line"
forget; keys "ue"; quiet 0.5
check "typing what it predicted keeps it"      no "$(yes_if on_screen "# first line"$'\n'"# first line")"
keys "$RIGHT"; quiet 0.2; run ""
check "Right arrow accepts all of it"          "true one two" "$(last)"
suggest; run ""
check "Enter runs only what was typed"         "tr" "$(last)"
forget; keys "echo done"
sees  "a description can come without a suggestion" "# only a description"
keys "$RIGHT"; run ""
check "and then there's nothing to accept"     "echo done" "$(last)"

section "a suggestion never outlives its line"
# After each key, Right arrow must not bring "true one two" back.
for name key in "Ctrl-U" "$CTRL_U" "Ctrl-W" "$CTRL_W"; do
  suggest; keys "$key$RIGHT"; run "true after-$name"
  check "$name clears it"                      "true after-$name" "$(last)"
done
run "true previous"; suggest; keys "$UP$RIGHT"; run ""
check "Up arrow clears it"                     "true previous" "$(last)"
suggest; keys "x"; quiet 0.4; keys "$RIGHT"; run ""
check "typing something else clears it"        "trx" "$(last)"
suggest; keys "$BACKSPACE$RIGHT"; quiet 0.2; run ""
check "Backspace to one character clears it"   "t" "$(last)"
forget; keys $'\e[200~tr\e[201~'
sees  "pasted text gets a suggestion"          "ue one two"
clear_line
keys "true ab$LEFT$LEFT${RIGHT}X"; run ""
check "inside the line, Right arrow just moves" "true aXb" "$(last)"
suggest; keys "$CTRL_A$RIGHT"; keys "X"; run ""
check "even while a suggestion is showing"     "tXr" "$(last)"

section "slow answers"
forget; keys "slow"; keys "er"
sees  "you can keep typing meanwhile"          "er" 0.8
clear_line; quiet 1.5
check "an answer for an old line is dropped"   no "$(yes_if on_screen "late")"
run "sleep 30 &!"; run "job=\$!"
keys "slow"; quiet 0.2; keys "x"; quiet 0.2; keys "$CTRL_U"
run "kill -0 \$job && print alive >| $T/out; kill \$job"
check "cancelling leaves your background jobs alone" alive "$(<$T/out)"
run "[[ -t 2 ]] && print yes >| $T/out"
check "and error messages still show"          yes "$(<$T/out)"
pty_stop

for order in "async-ghost keycatch" "keycatch async-ghost"; do
  section "with keycatch: ${order/ /, then }"
  rm -f $KEYCATCH_LOG
  pty_start "$(for p in ${=order}; do print -r -- "source ${(q)AWA_CODE}/$p.plugin.zsh"; done); $backend"
  suggest
  check "ghost text shows"                     yes "$(yes_if on_screen "ue one two")"
  check "both keys are logged"                 "t r" "$(cut -f2 $KEYCATCH_LOG | paste -sd' ' -)"
  keys "$RIGHT"; quiet 0.2; run ""
  check "and accepting works"                  "true one two" "$(last)"
  pty_stop
done

summary
