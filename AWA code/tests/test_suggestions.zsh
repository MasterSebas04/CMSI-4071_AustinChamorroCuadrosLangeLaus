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
  check "description names every form of the option" "-a, --all: do not ignore entries starting with ." "$(desc_of $r)"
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

  # The command name becomes a cache file name: it must never escape the cache.
  check "a path uses its file name's page (/usr/bin/ls --al)" \
        "/usr/bin/ls --all" "$(cmd_of "$(_ghost_from_man "/usr/bin/ls --al")")"
  check "quoted command name works ('ls' --al)" \
        "'ls' --all" "$(cmd_of "$(_ghost_from_man "'ls' --al")")"
  mkdir -p $T/cache/escape-check
  _ghost_from_man "../escape-check/evil --x" >/dev/null
  _ghost_from_man "../../evil2 --x" >/dev/null
  _ghost_from_man '$HOME --x' >/dev/null
  _ghost_from_man ".hidden --x" >/dev/null
  # (paths become their file name, so evil.flags inside the cache is fine)
  check "nothing written outside the cache folder" \
        "" "$(find $T -path $XDG_CACHE_HOME/async-ghost -prune -o -name '*.flags' -print)"
  check "no hidden or \$var cache files" \
        "" "$(find $XDG_CACHE_HOME/async-ghost -name '.*' -o -name '*HOME*')"
  check "no nested folders inside the cache" \
        "" "$(find $XDG_CACHE_HOME/async-ghost -mindepth 1 -type d)"
  check "a leading - is never passed to man (--x --y)" \
        "no" "$(yes_if _ghost_from_man "--x --y")"
  check "unsafe names are refused by the cache helper too" \
        "no" "$(yes_if _ghost_flags_file ../x)"
else
  print "  skip   man pages not installed"
fi

# --- history -------------------------------------------------------------------
section "history (_awa_history_suggest)"
cd $T/elsewhere
seed "git status" 0 $T/dirA
r=$(_awa_history_suggest "git st")
check "completes from history"                       "git status" "$(cmd_of $r)"
check "just the command, no description"         "git status" "$r"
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

# No clear winner: suggest only the part all the matches share.
clear_history
seed "sudo pacman -S git-lfs" 0 ''; seed "sudo pacman -S hf" 0 ''; seed "sudo pacman -S cmake" 0 ''
r=$(_awa_history_suggest "sudo pac")
check "toss-up: only the shared part is suggested"   "sudo pacman -S " "$(cmd_of $r)"
seed "sudo pacman-mirrors --fasttrack" 0 ''
check "a few odd commands don't block it (2/3 rule)" "sudo pacman -S " "$(cmd_of "$(_awa_history_suggest "sudo pac")")"
clear_history
seed "sudo pacman -S vim" 0 ''; seed "sudo pacman -S git" 0 ''
seed "sudo pacman -Syu" 0 ''; seed "sudo pacman -Syyu" 0 ''
check "never ends mid-word (-S vs -Syu, half each)" "sudo pacman " "$(cmd_of "$(_awa_history_suggest "sudo pac")")"
check "adding only a space: no suggestion"          "no" "$(yes_if _awa_history_suggest "sudo pacman")"
clear_history
# 2 of the 3 commands start "make test", but by runs it's only 4 of 7.
repeat 2 seed "make test unit" 0 ''; repeat 2 seed "make test e2e" 0 ''; repeat 3 seed "make docs" 0 ''
check "the 2/3 rule counts runs, not commands"       "no" "$(yes_if _awa_history_suggest "make")"
clear_history
seed "cd ~/code/awa" 0 ''; seed "cd ~/code/site" 0 ''
check "shared part can stop at a /"                  "cd ~/code/" "$(cmd_of "$(_awa_history_suggest "cd ~")")"
clear_history
seed "git status" 0 ''; seed "git status -sb" 0 ''
check "shared part can be a whole command"           "git status" "$(cmd_of "$(_awa_history_suggest "git st")")"
clear_history
seed "ls /tmp" 0 $T/dirA; seed "ls /var" 0 $T/dirA
check "toss-up with nothing shared: no suggestion"   "no" "$(yes_if _awa_history_suggest "ls /")"
seed "ls /var" 0 $T/dirA
check "run twice as often: whole command wins"       "ls /var" "$(cmd_of "$(_awa_history_suggest "ls /")")"
clear_history
seed "echo 'a|b' x" 0 ''; seed "echo 'a|b' y" 0 ''
check "| inside commands doesn't break the split"    "echo 'a|b' " "$(cmd_of "$(_awa_history_suggest "echo")")"

clear_history
seed "echo it's here" 0 $T/dirA
check "apostrophes survive SQL quoting"              "echo it's here" "$(cmd_of "$(_awa_history_suggest "echo it")")"
seed "echo 50%" 0 $T/dirA
check "% in input is literal, not a wildcard"        "echo 50%" "$(cmd_of "$(_awa_history_suggest "echo 50")")"
seed "echo abc" 0 $T/dirA
check "_ in input is literal, not a wildcard"        "no" "$(yes_if _awa_history_suggest "echo a_")"

# --- what you usually run after your last command (_awa_load_next) ---------------
section "after the previous command (_awa_load_next)"
# seed_in SESSION COMMAND EXIT_CODE  ->  one row, as if run in terminal SESSION
seed_in() {
  _awa_sql "INSERT INTO commands (command, cwd, exit_code, session)
            VALUES ($(_awa_sql_quote "$2"), '', $3, $(_awa_sql_quote "$1"));"
}

clear_history
repeat 3 seed "git checkout main" 0 ''          # the most used "git c..." overall
seed_in s1 "git add ." 0
seed_in s1 "git commit -m wip" 0
_awa_load_next "git add ."
check "what followed the last command wins"      "git commit -m wip" "$(_awa_history_suggest "git c")"
_AWA_NEXT=()
check "without it, most used wins (as before)"   "git checkout main" "$(_awa_history_suggest "git c")"

clear_history
seed_in s1 "git add ." 0
seed_in s2 "npm run dev" 0                      # another terminal, in between
seed_in s1 "git commit -m wip" 0
_awa_load_next "git add ."
check "two terminals don't mix"                  "git commit -m wip" "${(j:|:)_AWA_NEXT}"

clear_history
seed_in s1 "git add ." 0; seed_in s1 "git commit -m fix" 0
seed_in s1 "git add ." 0; seed_in s1 "git commit -m wip" 0
seed_in s1 "git add ." 0; seed_in s1 "git commit -m wip" 0
seed_in s1 "git add ." 0; seed_in s1 "git comit -m x" 1     # a typo that failed
_awa_load_next "git add ."
check "most often first, failed ones left out"   "git commit -m wip|git commit -m fix" "${(j:|:)_AWA_NEXT}"

seed "ls /etc" 0 ''
check "nothing in the list matches: normal history" "ls /etc" "$(_awa_history_suggest "ls /")"
_AWA_NEXT=()                                    # don't affect the tests below

# --- importing an existing zsh history file ---------------------------------------
section "history import (awa-import)"
clear_history
# The import skips commands that don't run on this machine. These stand-ins
# make sure docker/make count as installed even where they aren't.
docker() { :; }; make() { :; }
# A history file in zsh's extended format (": time:duration;command"), with a
# multi-line command and a private (space-prefixed) one.
print -r -- ': 1700000000:0;git status -sb
: 1700000001:0;for f in *.txt; do\
  echo $f\
done
: 1700000002:0; echo my-secret-token
: 1700000003:0;docker compose up -d --build' > $T/hist
count() { _awa_sql "SELECT COUNT(*) FROM commands WHERE $1;" }
out=$(awa-import $T/hist)
check "reports how many were imported"               "awa: imported 3 commands from $T/hist" "$out"
check "imported commands are suggested"              "git status -sb" "$(cmd_of "$(_awa_history_suggest "git st")")"
check "the newest entry is imported too"             "docker compose up -d --build" "$(cmd_of "$(_awa_history_suggest "docker c")")"
check "multi-line commands stay one command"         1 "$(count "command LIKE 'for f in%done'")"
check "space-prefixed (private) lines are skipped"   0 "$(count "command LIKE '%secret%'")"
awa-import $T/hist >/dev/null
check "importing twice doesn't double-count"         3 "$(count "cwd = ''")"
seed "git status" 0 $T/dirA
awa-import $T/hist >/dev/null
check "re-import keeps commands AWA recorded itself" 1 "$(count "cwd = '$T/dirA'")"
_awa_sql "UPDATE settings SET value = '2' WHERE key = 'max_history';"
awa-import $T/hist >/dev/null
check "only the newest max_history are imported"     "docker compose up -d --build" \
      "$(_awa_sql "SELECT group_concat(command, '|') FROM (SELECT command FROM commands WHERE cwd = '' ORDER BY id);")"
_awa_sql "UPDATE settings SET value = '1000' WHERE key = 'max_history';"
# A line ending in "\" continues onto the next; when that next line is empty
# the command is saved with a trailing newline, which must be stripped.
print -r -- $': 1700000000:0;git push\\\n\n: 1700000001:0;git pull' > $T/trail
awa-import $T/trail >/dev/null
check "trailing newlines are stripped on import"     0 "$(count "command LIKE '%'||char(10)")"
# Plain format (no timestamps), like ~/.zhistory on Manjaro.
print -r -- $'make test\nmake install' > $T/plain
awa-import $T/plain >/dev/null
check "plain-format files work too"                  "make test|make install" \
      "$(_awa_sql "SELECT group_concat(command, '|') FROM (SELECT command FROM commands WHERE cwd = '' ORDER BY id);")"
check "missing file: error, nothing imported"        "no" "$(yes_if awa-import $T/nope 2>/dev/null)"

# Typos and programs that aren't installed are skipped.
alias myalias='ls -l'; myfunc() { :; }
print -r -- 'gti status
sl
sudo gti push
notinstalled-xyz --help
/nonexistent/bin/tool
git status
sudo ls /root
sudo -u root ls
FOO=1 git log
env A=1 git diff
myalias
myfunc arg
cd /tmp
for f in a b; do echo $f; done
/bin/sh -c true
./build.sh
'"'git'"' show' > $T/typos
out=$(awa-import $T/typos)
imported() { _awa_sql "SELECT group_concat(command, '|') FROM (SELECT command FROM commands WHERE cwd = '' ORDER BY id);" }
check "typos and missing programs are skipped" \
      "git status|sudo ls /root|sudo -u root ls|FOO=1 git log|env A=1 git diff|myalias|myfunc arg|cd /tmp|for f in a b; do echo \$f; done|/bin/sh -c true|./build.sh|'git' show" \
      "$(imported)"
check "the message says how many were skipped" \
      "awa: imported 12 commands from $T/typos (skipped 5 that don't run here: typos or programs not installed)" "$out"
print -r -- 'git status' > $T/clean
check "no skip note when nothing was skipped"        "awa: imported 1 commands from $T/clean" "$(awa-import $T/clean)"

# --- the whole backend: which source wins ----------------------------------------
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

# A complete flag with nothing to complete still gets its description; the
# "suggestion" is the line itself, so there's nothing to accept.
if man -w mkdir &>/dev/null; then
  clear_history
  r=$(backend "mkdir -p")
  check "complete flag: the line comes back unchanged"   "mkdir -p" "$(cmd_of $r)"
  check "complete flag: its description is shown" \
        "-p, --parents: no error if existing, make parent directories as needed, with their file modes unaffected by any -m option" "$(desc_of $r)"
  check "bundled complete flags are each described (ls -la)" \
        "-l: use a long listing format${GHOST_DESC_SEP}-a, --all: do not ignore entries starting with ." "$(desc_of "$(backend "ls -la")")"
  check "after a space: nothing (the flag is done)"     "" "$(backend "mkdir -p ")"
  check "undocumented flag: nothing"                     "" "$(backend "ls --zzz")"
  seed "mkdir -p src/utils" 0 $T/dirA
  check "a history suggestion still wins over the description" \
        "mkdir -p src/utils" "$(cmd_of "$(backend "mkdir -p")")"
  clear_history
fi

# --- describing a suggestion by its flags (_ghost_explain_flags) -------------------
section "flag explanations (_ghost_explain_flags)"
# Flags come back separated by GHOST_DESC_SEP; show them joined with " | ".
explain() { local r; r=$(_ghost_explain_flags "$1" "$2"); print -r -- "${r//$GHOST_DESC_SEP/ | }" }
if man -w ls &>/dev/null; then
  check "history suggestion is described by its flags" \
        "-l: use a long listing format" "${$(desc_of "$(backend "ls -l")")%%$GHOST_DESC_SEP*}"
  check "bundled short flags are split (-la)" \
        "-l: use a long listing format | -a, --all: do not ignore entries starting with ." "$(explain "ls" "ls -la")"
  check "short and long forms are both named (--all -> -a, --all)" \
        "-a, --all: do not ignore entries starting with ." "$(explain "ls" "ls --all")"
  check "a value part is dropped from each form (-w, --width=COLS)" \
        "-w, --width:" "$(explain "ls" "ls -w 80" | cut -d' ' -f1,2)"
  check "long flags; =value is ignored (--color=auto)" \
        "--color: color the output WHEN; more info below" "$(explain "ls" "ls --color=auto")"
  check "flags already typed aren't explained again" \
        "-a, --all: do not ignore entries starting with ." "$(explain "ls -l " "ls -l -a")"
  check "wrappers are skipped (sudo ls -a)" \
        "-a, --all: do not ignore entries starting with ." "$(explain "sudo" "sudo ls -a")"
  check "pipeline: the last command's page (ls | grep -i)" \
        "yes" "$(yes_if test "$(explain "ls | gr" "ls | grep -i x")" != "${$(explain "ls | gr" "ls | grep -i x")#-i, --ignore-case: Ignore case}")"
  check "no flags: no description"                    "" "$(explain "cd" "cd ~/code")"
  check "undocumented flags are left out"             "" "$(explain "ls" "ls --zzz")"
  r=$(explain "ls" "ls --quoting-style=c")
  check "long descriptions are not cut off"          "yes" "$(yes_if test $#r -gt 100)"
fi
if man -w git-commit &>/dev/null; then
  check "subcommand: its own page (git commit --amend)" \
        "yes" "$(yes_if test "$(explain "git com" "git commit --amend")" != "${$(explain "git com" "git commit --amend")#--amend: Replace the tip}")"
fi

# --- tips for shell symbols (_ghost_symbol_tip) ------------------------------------
section "symbol tips (_ghost_symbol_tip)"
clear_history
tip() { _ghost_symbol_tip "$1" | cut -d' ' -f1-2 }    # just "| (pipe):" etc.
check "| right after typing it"                      "| (pipe):" "$(tip "ls |")"
check "| with a space after it"                      "| (pipe):" "$(tip "ls | ")"
check "&&"                                           "&& (and):" "$(tip "make && ")"
check "||"                                           "|| (or):" "$(tip "make || ")"
check ";"                                            "; :" "$(tip "cd /tmp; ")"
check "& (background)"                               "& (background):" "$(tip "sleep 9 &")"
check ">"                                            "> :" "$(tip "echo hi > ")"
check ">>"                                           ">> :" "$(tip "echo hi >> ")"
check "<"                                            "< :" "$(tip "sort < ")"
check "2>"                                           "2> :" "$(tip "make 2> ")"
check "2>&1 (zsh splits it in two)"                  "2>&1 :" "$(tip "make 2>&1")"
check "&>"                                           "&> :" "$(tip "make &> ")"
check "|&"                                           "|& :" "$(tip "make |& ")"
check "* while typing a word"                        "* (wildcard):" "$(tip "ls *.tx")"
check "gone once the next word starts"               "no" "$(yes_if _ghost_symbol_tip "ls | gr")"
check "gone after the wildcard word is done"         "no" "$(yes_if _ghost_symbol_tip "ls *.txt ")"
check "not inside quotes (\"a|b\")"                  "no" "$(yes_if _ghost_symbol_tip 'echo "a|b"')"
check "not for a quoted * (\"*\")"                   "no" "$(yes_if _ghost_symbol_tip 'echo "*"')"
check "a plain 1 isn't 2>&1"                         "no" "$(yes_if _ghost_symbol_tip "head -n 1")"
check "can be turned off (GHOST_SYMBOL_TIPS=0)"      "no" "$(GHOST_SYMBOL_TIPS=0; yes_if _ghost_symbol_tip "ls |")"

r=$(backend "ls | ")
check "backend: tip alone, line unchanged"           "ls | " "$(cmd_of $r)"
check "backend: tip is the description"              "| (pipe):" "$(desc_of $r | cut -d' ' -f1-2)"
seed "ls | grep -i x" 0 $T/dirA
r=$(backend "ls | ")
check "backend: a history suggestion still comes"    "ls | grep -i x" "$(cmd_of $r)"
check "backend: tip on top of its flag lines" \
      "| (pipe):|-i, --ignore-case:" "$(desc_of $r | tr "$GHOST_DESC_SEP" '\n' | cut -d' ' -f1-2 | paste -sd'|')"
clear_history

summary
