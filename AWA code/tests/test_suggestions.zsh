# tests/test_suggestions.zsh
# Unit tests for where autocomplete suggestions come from: man-page flags,
# and command history. Calls the functions directly, so no
# terminal is needed.

source ${0:A:h}/lib.zsh
source "$AWA_CODE/awa-history.plugin.zsh" >/dev/null
source "$AWA_CODE/async-ghost.plugin.zsh" >/dev/null

# Suggestions come back as "command<TAB>description"; these split them.
cmd_of()  { print -r -- "${1%%$'\t'*}" }
desc_of() { print -r -- "${1#*$'\t'}" }

# seed COMMAND EXIT_CODE DIR  ->  add one row to the history database
seed() {
  _awa_sql "INSERT INTO commands (command, cwd, exit_code)
            VALUES ($(_awa_sql_quote "$1"), $(_awa_sql_quote "$3"), $2);"
}
clear_history() { _awa_sql "DELETE FROM commands;" }

mkdir -p $T/dirA $T/dirB $T/elsewhere

# --- man-page flags ------------------------------------------------------------
section "man-page flags (_ghost_from_man)"
if man -w ls &>/dev/null; then
  r=$(_ghost_from_man "ls --al")
  check "ls --al completes to --all"                 "ls --all" "$(cmd_of $r)"
  check "description comes from the man page"        "do not ignore entries starting with ." "$(desc_of $r)"
  check "ls --block completes, dropping =SIZE"       "ls --block-size" "$(cmd_of "$(_ghost_from_man "ls --block")")"
  check "earlier words are kept"                     "ls -l --all" "$(cmd_of "$(_ghost_from_man "ls -l --al")")"
  check "not a flag: no suggestion"                  "no" "$(yes_if _ghost_from_man "ls Doc")"
  check "after a space: no suggestion"               "no" "$(yes_if _ghost_from_man "ls --all ")"
  check "command name alone: no suggestion"          "no" "$(yes_if _ghost_from_man "ls")"
  check "flags are cached after the first lookup"    "yes" "$(yes_if test -s $XDG_CACHE_HOME/async-ghost/ls.flags)"
  check "unknown flag prefix: no suggestion"         "no" "$(yes_if _ghost_from_man "ls --zzz")"
  check "command without a man page: no suggestion"  "no" "$(yes_if _ghost_from_man "notarealcmd --x")"

  if man -w git-commit &>/dev/null; then
    check "subcommand uses its own page (git commit --am -> --amend)" \
          "git commit --amend" "$(cmd_of "$(_ghost_from_man "git commit --am")")"
    check "subcommand page is cached as git-commit" \
          "yes" "$(yes_if test -s $XDG_CACHE_HOME/async-ghost/git-commit.flags)"
    check "subcommand after a flag still finds it (git commit -a --am)" \
          "git commit -a --amend" "$(cmd_of "$(_ghost_from_man "git commit -a --am")")"
  fi
  check "an argument isn't taken as a subcommand (ls Documents --al)" \
        "ls Documents --all" "$(cmd_of "$(_ghost_from_man "ls Documents --al")")"
  # wrappers: skipped, along with their own options
  check "wrapper is skipped (sudo ls --al -> --all)" \
        "sudo ls --all" "$(cmd_of "$(_ghost_from_man "sudo ls --al")")"
  check "wrapper option's argument is skipped (sudo -u root ls --al)" \
        "sudo -u root ls --all" "$(cmd_of "$(_ghost_from_man "sudo -u root ls --al")")"
  check "nested wrappers and VAR=x (FOO=1 time nice -n 5 ls --al)" \
        "FOO=1 time nice -n 5 ls --all" "$(cmd_of "$(_ghost_from_man "FOO=1 time nice -n 5 ls --al")")"
  check "env with assignments (env A=1 B=2 ls --al)" \
        "env A=1 B=2 ls --all" "$(cmd_of "$(_ghost_from_man "env A=1 B=2 ls --al")")"
  check "timeout's duration is skipped (timeout 5 ls --al)" \
        "timeout 5 ls --all" "$(cmd_of "$(_ghost_from_man "timeout 5 ls --al")")"
  if man -w sudo &>/dev/null; then
    check "a flag right after the wrapper is the wrapper's own (sudo --pre)" \
          "sudo --preserve-env" "$(cmd_of "$(_ghost_from_man "sudo --pre")")"
  fi

  # pipelines and lists: the command after the last separator
  check "pipeline uses the last command (ls | grep --ignore-c)" \
        "ls | grep --ignore-case" "$(cmd_of "$(_ghost_from_man "ls | grep --ignore-c")")"
  check "&& uses the command after it (cd /tmp && ls --al)" \
        "cd /tmp && ls --all" "$(cmd_of "$(_ghost_from_man "cd /tmp && ls --al")")"
  check "; and a wrapper together (cd /tmp; sudo ls --al)" \
        "cd /tmp; sudo ls --all" "$(cmd_of "$(_ghost_from_man "cd /tmp; sudo ls --al")")"
  check "flag right after a pipe: no suggestion (ls | --x)" \
        "no" "$(yes_if _ghost_from_man "ls | --x")"
else
  print "  skip   man pages not installed"
fi

# --- history -------------------------------------------------------------------
section "history (_awa_history_suggest)"
cd $T/elsewhere
seed "git status" 0 $T/dirA
r=$(_awa_history_suggest "git st")
check "completes from history"                       "git status" "$(cmd_of $r)"
check "labelled as history"                          "from your history" "$(desc_of $r)"
check "exact match: no suggestion"                   "no" "$(yes_if _awa_history_suggest "git status")"
check "empty input: no suggestion"                   "no" "$(yes_if _awa_history_suggest "")"

seed "notacmd --flag" 127 $T/dirA
check "command that only ever failed is not offered" "no" "$(yes_if _awa_history_suggest "notacmd")"
seed "make test" 2 $T/dirA; seed "make test" 0 $T/dirA
check "command that succeeded once is offered"       "make test" "$(cmd_of "$(_awa_history_suggest "make t")")"

clear_history
seed "ls /etc" 0 $T/dirA; seed "ls /etc" 0 $T/dirA; seed "ls /usr" 0 $T/dirB
check "most-used wins in another directory"          "ls /etc" "$(cmd_of "$(_awa_history_suggest "ls /")")"
cd $T/dirB
check "same directory beats most-used"               "ls /usr" "$(cmd_of "$(_awa_history_suggest "ls /")")"
cd $T/elsewhere

clear_history
seed "ls /tmp" 0 $T/dirA; seed "ls /var" 0 $T/dirA
check "ties go to the most recent"                   "ls /var" "$(cmd_of "$(_awa_history_suggest "ls /")")"

clear_history
seed "echo it's here" 0 $T/dirA
check "apostrophes survive SQL quoting"              "echo it's here" "$(cmd_of "$(_awa_history_suggest "echo it")")"
seed "echo 50%" 0 $T/dirA
check "% in input is literal, not a wildcard"        "echo 50%" "$(cmd_of "$(_awa_history_suggest "echo 50")")"
seed "echo abc" 0 $T/dirA
check "_ in input is literal, not a wildcard"        "no" "$(yes_if _awa_history_suggest "echo a_")"

# --- the whole backend: which source wins ----------------------------------------
# _ghost_backend has a 0.4s fake delay, so this section takes a few seconds.
section "backend priority (_ghost_backend)"
clear_history
backend() { print -r -- "$1" | _ghost_backend }
if man -w ls &>/dev/null; then
  seed "ls --almost-all" 0 $T/dirA
  check "man-page flags come before history"         "ls --all" "$(cmd_of "$(backend "ls --al")")"
fi
clear_history
seed "ls -lart" 0 $T/dirA
check "history is used when no flag matches"         "ls -lart" "$(cmd_of "$(backend "ls -l")")"
check "nothing matches: empty output"                "" "$(backend "zzzz")"

summary
