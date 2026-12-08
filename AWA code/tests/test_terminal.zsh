# tests/test_terminal.zsh
# End-to-end tests: starts a real interactive zsh in a pseudo-terminal (zsh/zpty),
# types into it, and checks what appears on screen and which command runs.
# Keystrokes, ghost text and keybindings only work in a real terminal, so they
# can't be tested by calling functions directly.

source ${0:A:h}/lib.zsh
zmodload zsh/zpty

RIGHT=$'\e[C' LEFT=$'\e[D' ENTER=$'\r' CTRL_U=$'\x15'

# start PLUGIN...  ->  interactive zsh with these plugins loaded, in this order.
# Every command that runs is written to $T/ran, so tests can check it.
start() {
  zpty -b sh "zsh -f -i"
  zpty -w sh "PS1='> '"
  zpty -w sh "preexec() { print -r -- \"\$1\" >| $T/ran }"
  local p
  for p in "$@"; do zpty -w sh "source '$AWA_CODE/$p.plugin.zsh'"; done
  # A fixed suggestion source, so tests don't depend on your real history:
  # anything that "ls -la" starts with suggests "ls -la".
  # (_ghost_backend asks _awa_history_suggest when it's defined.)
  zpty -w sh "_awa_history_suggest() { [[ 'ls -la' == \"\$1\"* && 'ls -la' != \"\$1\" ]] && print -r -- 'ls -la'\$'\\t''long listing, including hidden files' }"
  sleep 1; screen >/dev/null
}
stop()   { zpty -d sh }
keys()   { zpty -w -n sh "$1" }
run()    { keys "$1$ENTER"; sleep 0.5 }
last()   { print -r -- "$(<$T/ran)" }
# Everything drawn since the last call.
screen() { local chunk out=""; while zpty -rt sh chunk 2>/dev/null; do out+=$chunk; done; print -r -- "$out" }
# wait_screen  ->  what's drawn once the background suggestion has had time to arrive
wait_screen() { sleep 1.2; screen }

# --- drawing and accepting -------------------------------------------------------
section "ghost text"
start async-ghost
keys "ls"; out=$(wait_screen)
check "suggestion appears for 'ls'"            yes "$(yes_if test "${out}" != "${out#*-la}")"
check "description appears under it"           yes "$(yes_if test "${out}" != "${out#*long listing}")"
check "each flag gets its own # line"          yes "$(yes_if test "${out}" != "${out#*\# -l:*\# -a, --all:}")"
check "no literal \\n drawn on screen"          no "$(yes_if test "${out}" != "${out#*\\n}")"
keys "$RIGHT$ENTER"; sleep 0.5
check "Right arrow accepts the suggestion"     "ls -la" "$(last)"

screen >/dev/null                         # forget the ls -la output above
keys "lsx"; out=$(wait_screen)
check "result for an old buffer is never drawn" no "$(yes_if test "${out}" != "${out#*-la}")"
keys "$CTRL_U"

screen >/dev/null
keys "l"; out=$(wait_screen)
check "1 character: no suggestion (GHOST_MINLEN)" no "$(yes_if test "${out}" != "${out#*-la}")"
keys "$CTRL_U"

# A complete flag: its description shows, but there's nothing to accept.
screen >/dev/null
# (mkdir, not ls: the test history source above suggests "ls -la" for "ls -l")
keys "mkdir -p"; out=$(wait_screen)
check "complete flag shows its description (mkdir -p)" yes "$(yes_if test "${out}" != "${out#*\# -p, --parents:}")"
keys "$RIGHT$ENTER"; sleep 0.5               # runs `mkdir -p` (no folder: a harmless error)
check "Right arrow accepts nothing for it"     "mkdir -p" "$(last)"

# A symbol tip shows under the prompt after typing |, and goes at the next word.
screen >/dev/null
keys "echo hi | "; out=$(wait_screen)
check "typing | shows the pipe tip"            yes "$(yes_if test "${out}" != "${out#*"# | (pipe):"}")"
keys "$CTRL_U"

# Flag hints show under the prompt after a command and a space.
screen >/dev/null
keys "grep "; out=$(wait_screen)
check "typing a command shows flag hints"      yes "$(yes_if test "${out}" != "${out#*"# try -v, --invert-match:"}")"
keys "$CTRL_U"

keys "ls"; sleep 1.2; screen >/dev/null   # suggestion is showing now
keys $'\x7f'; out=$(wait_screen)
check "Backspace clears the old suggestion"    no "$(yes_if test "${out}" != "${out#*-la}")"
keys "$CTRL_U"

# --- stale suggestions: keys other than typing must clear it too -------------------
# Each: get the "ls -la" suggestion, press KEY, then Right arrow. If the old
# suggestion survived, Right would put "ls -la" back on the line.
run "echo up"
keys "ls"; sleep 1.2; keys "$CTRL_U$RIGHT"; run "echo after"
check "Ctrl-U clears the suggestion"           "echo after" "$(last)"
keys "ls"; sleep 1.2; keys $'\x17'"$RIGHT"; run "echo after2"
check "Ctrl-W clears the suggestion"           "echo after2" "$(last)"
run "echo up"
keys "ls"; sleep 1.2; keys $'\e[A'"$RIGHT"; run ""
check "Up arrow clears the suggestion"         "echo up" "$(last)"
screen >/dev/null
keys $'\e[200~ls\e[201~'; out=$(wait_screen)     # bracketed paste
check "pasted text gets a suggestion"          yes "$(yes_if test "${out}" != "${out#*-la}")"
keys "$CTRL_U"
keys "ls"; sleep 1.2; keys " -"; out=$(screen)
check "typing what's suggested keeps it showing" yes "$(yes_if test "${out}" != "${out#*la}")"
keys "$CTRL_U"

keys "abc$LEFT$LEFT${RIGHT}X$ENTER"; sleep 0.5
check "Right arrow moves the cursor when there's no suggestion" "abXc" "$(last)"

run "sleep 30 &!"
keys "ls"; keys "x"; sleep 0.5; keys "$CTRL_U"
run "kill -0 \$! 2>/dev/null && print alive >| $T/job || print dead >| $T/job"
check "typing doesn't kill the user's background job (\$! bug)" alive "$(<$T/job)"

# Enter while a suggestion is showing: "ls" runs, and the next prompt is drawn.
keys "ls"; wait_screen >/dev/null; keys "$ENTER"; out=$(wait_screen)
check "Enter with a suggestion showing runs only what was typed" "ls" "$(last)"
check "the prompt comes back after that"       yes "$(yes_if test "${out}" != "${out%> *}")"

# A slow backend, so the next key always cancels a request that's still running.
run "_ghost_backend() { sleep 1 }"
keys "ls"; sleep 0.2; keys "x"; sleep 0.2; keys "$CTRL_U"
run "[[ -t 2 ]] && print yes >| $T/err || print no >| $T/err"
check "cancelling a request doesn't hide error messages" yes "$(<$T/err)"
stop

# --- model suggestions: context, and stopping when you type again ----------------
section "model suggestions in a terminal"
mkdir -p $T/bin
# Stand-in awa-client: saves the history it was given, waits 2 s like a slow
# model, then notes that it finished and answers.
cat > $T/bin/awa-client <<STUB
#!/bin/sh
cat > $T/ctx
sleep 2
echo finished >> $T/model-finished
echo "echo hello from the model"
STUB
chmod +x $T/bin/awa-client
rm -f $T/model-finished $T/ctx
start async-ghost
run "path=($T/bin \$path); rehash; AWA_MODEL_COMPLETE=1 AWA_COMPLETE_PAUSE=0.3"
run "echo first-command"
screen >/dev/null
keys "echo h"; sleep 3.5; out=$(screen)
check "the model's guess is shown"             yes "$(yes_if test "${out}" != "${out#*from the model}")"
check "your recent commands are sent with it"  yes "$(yes_if grep -q first-command $T/ctx)"
keys "$CTRL_U"; rm -f $T/model-finished
keys "echo h"; sleep 0.8; keys "x"; sleep 3; keys "$CTRL_U"
# The first question (for "echo h") was stopped; only the one for "echo hx"
# may have finished.
check "typing again stops the model"           1 "$(wc -l < $T/model-finished 2>/dev/null | tr -d ' ' || echo 0)"
stop

# --- awa-shell: flag hints are always on ---------------------------------------------
section "awa-shell"
# Started with hints turned off in the environment: awa-shell turns them back on.
zpty -b sh "env GHOST_FLAG_HINTS=0 '$AWA_CODE/awa-shell'"
sleep 3; screen >/dev/null
keys "grep "; out=$(wait_screen)
check "flag hints are on in awa-shell"         yes "$(yes_if test "${out}" != "${out#*"# try -v, --invert-match:"}")"
keys "$CTRL_U"
stop

# --- together with keycatch, in both load orders -----------------------------------
for order in "async-ghost keycatch" "keycatch async-ghost"; do
  section "with keycatch, loaded as: ${order// / then }"
  rm -f $KEYCATCH_LOG
  start ${=order}
  : >| $KEYCATCH_LOG                        # forget the keys typed while loading
  keys "ls"; out=$(wait_screen)
  check "ghost text still appears"             yes "$(yes_if test "${out}" != "${out#*-la}")"
  check "keycatch logged both keys"            2 "$(wc -l < $KEYCATCH_LOG | tr -d ' ')"
  keys "$CTRL_U"
  run "keycatch-off"; : >| $KEYCATCH_LOG
  keys "ls"; out=$(wait_screen)
  check "ghost text works after keycatch-off"  yes "$(yes_if test "${out}" != "${out#*-la}")"
  check "nothing logged after keycatch-off"    0 "$(wc -l < $KEYCATCH_LOG | tr -d ' ')"
  stop
done

summary
