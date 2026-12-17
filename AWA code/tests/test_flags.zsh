# tests/test_flags.zsh
# Tests for how async-ghost.plugin.zsh reads flags out of man pages.
#
# test_suggestions.zsh uses the computer's own man pages, whose wording is different
# on macOS and Linux. Here `man` is a fake with a few made-up pages, so these
# tests give the same result everywhere.

source ${0:A:h}/lib.zsh
source "$AWA_CODE/async-ghost.plugin.zsh" >/dev/null

mkdir -p $T/bin $T/man
print -r -- "#!/bin/sh
[ \"\$1\" = -w ] && { [ -f '$T/man/'\"\$2\" ]; exit; }
echo \"\$1\" >> '$T/man-calls'
cat '$T/man/'\"\$1\"" > $T/bin/man
chmod +x $T/bin/man; path=($T/bin $path); rehash

# GNU style: "-a, --all   description" on one line, or the description on the next.
cat > $T/man/gnu <<'END'
NAME
       gnu - a made-up command

OPTIONS
       -a, --all  show everything.  This second sentence is dropped.

       -w, --width=COLS
              set the width
              over two lines

       -l     long format

       --color[=WHEN]
              color the output

       -U<n>, --unified=<n>
              lines of context

       --nodesc
       --almost-all  nearly everything

       Some text that mentions -z in a sentence.
END
# BSD (macOS) style: short flags only.
cat > $T/man/bsd <<'END'
DESCRIPTION
     The following options are available:

     -@      Display extended attributes.

     -h      Human-readable sizes.
END
print -r -- '     --amend   replace the last commit' > $T/man/gnu-commit
print -r -- '     --ls      list containers' > $T/man/gnu-container-ls
print -r -- '     --container-only   x' > $T/man/gnu-container
print -r -- '     --preserve-env   keep the environment' > $T/man/sudo

TAB=$'\t'

section "reading a man page (_ghost_man_flags)"
check "GNU style: every flag with its description" \
"-a, --all${TAB}show everything.  This second sentence is dropped.
-w, --width=COLS${TAB}set the width
-l${TAB}long format
--color[=WHEN]${TAB}color the output
-U<n>, --unified=<n>${TAB}lines of context
--nodesc${TAB}
--almost-all${TAB}nearly everything" "$(_ghost_man_flags gnu)"
check "BSD style" "-@${TAB}Display extended attributes.
-h${TAB}Human-readable sizes." "$(_ghost_man_flags bsd)"
check "no page: nothing"                       "" "$(_ghost_man_flags nopage)"

section "spellings of one flag (_ghost_flag_forms)"
forms() { local -a reply; _ghost_flag_forms "$1"; print -r -- "${(j:|:)reply}" }
check "short and long"                         "-a|--all" "$(forms "-a, --all")"
check "=VALUE is dropped"                      "-w|--width" "$(forms "-w, --width=COLS")"
check "[=VALUE] is dropped"                    "--color" "$(forms "--color[=WHEN]")"
check "<n> is dropped"                         "-U|--unified" "$(forms "-U<n>, --unified=<n>")"
check "a separate value is dropped"            "-o" "$(forms "-o file")"
check "a lone - isn't a flag"                  "" "$(forms "-")"

section "safe names (_ghost_plain_name)"
for n in ls git-commit g++ python3.12 a_b 7z; do check "allowed: $n" yes "$(yes_if _ghost_plain_name "$n")"; done
for n in "" . .hidden ../x a/b -rf '$x' 'a b' 'a;b' 'a*'; do
  check "refused: ${n:-(empty)}"               no "$(yes_if _ghost_plain_name "$n")"
done

section "which page (_ghost_man_page)"
# page LINE  ->  the page for the flag at the end of LINE
page() { local REPLY; _ghost_man_page ${(z)1} && print -r -- $REPLY || print none }
check "the command"                            gnu "$(page "gnu --x")"
check "a subcommand with its own page"         gnu-commit "$(page "gnu commit --x")"
check "two levels of subcommand"               gnu-container-ls "$(page "gnu container ls --x")"
check "an argument that isn't a subcommand"    gnu "$(page "gnu file.txt --x")"
check "stops at the first flag"                gnu "$(page "gnu -a commit --x")"
check "every separator starts over"            "bsd bsd bsd bsd bsd bsd" \
      "$(for s in '|' '||' '&&' ';' '&' '|&'; do page "gnu commit $s bsd --x"; done | paste -sd' ' -)"
check "wrappers and their options"             "bsd bsd bsd bsd bsd bsd" \
      "$(for w in "sudo" "sudo -u root" "sudo --user=root" "timeout 5" "timeout -s KILL 5" "env -u A B=1"; do page "$w bsd --x"; done | paste -sd' ' -)"
check "wrapper inside wrapper"                 bsd "$(page "A=1 sudo nice -n 5 xargs -n 1 bsd --x")"
check "the wrapper's own flag"                 sudo "$(page "sudo --x")"
check "a path uses the file name"              gnu "$(page "/opt/bin/gnu --x")"
check "no command: no page"                    "none none none" "$(page "--x") $(page "gnu | --x") $(page "A=1 --x")"
check "unsafe command: no page"                "none none" "$(page '$CMD --x') $(page ".x --x")"

section "completing a flag (_ghost_from_man)"
fm() { _ghost_from_man "$1" || print none }
check "long flag, with its description"        "gnu --all${TAB}-a, --all: show everything" "$(fm "gnu --al")"
check "first match in the page wins"           "gnu --all${TAB}-a, --all: show everything" "$(fm "gnu --a")"
check "more letters pick the other one"        "gnu --almost-all${TAB}--almost-all: nearly everything" "$(fm "gnu --alm")"
check "the value isn't included"               "gnu --width${TAB}-w, --width: set the width" "$(fm "gnu --wid")"
check "a lone - suggests the first flag (BSD)" "bsd -@${TAB}-@: Display extended attributes." "$(fm "bsd -")"
check "the rest of the line is kept"           "A=1 gnu -l x --color${TAB}--color: color the output" "$(fm "A=1 gnu -l x --col")"
check "subcommand"                             "gnu commit --amend${TAB}--amend: replace the last commit" "$(fm "gnu commit --am")"
check "complete, unknown, after a space, no flag" "none none none none" \
      "$(fm "gnu --almost-all") $(fm "gnu --zzz") $(fm "gnu --al ") $(fm "gnu al")"

section "the cache (_ghost_flags_file)"
cache=$XDG_CACHE_HOME/async-ghost
check "pages are cached by name"               yes "$(yes_if test -s $cache/gnu.flags)"
: >| $T/man-calls; fm "gnu --al" >/dev/null; fm "gnu --wid" >/dev/null
check "a cached page isn't read again"         0 "$(wc -l < $T/man-calls | tr -d ' ')"
check "an unsafe name is refused"              "no" "$(yes_if _ghost_flags_file ../evil)"
check "and writes nothing"                     "" "$(find $T -name 'evil*')"

section "explaining flags (_ghost_explain_flags)"
ex() { local r; r=$(_ghost_explain_flags "$1" "$2") && print -r -- "${r//$GHOST_DESC_SEP/ | }" || print none }
check "one flag"                               "-l: long format" "$(ex "gnu" "gnu -l")"
check "bundled flags, each explained"          "-l: long format | -a, --all: show everything" "$(ex "gnu" "gnu -la")"
check "a repeated flag once"                   "-a, --all: show everything" "$(ex "gnu" "gnu -a --all")"
check "already typed flags are left out"       "-w, --width: set the width" "$(ex "gnu -l " "gnu -l --width=5")"
check "unknown flags are left out"             "-l: long format" "$(ex "gnu" "gnu -l --zzz")"
check "only the last command of a pipeline"    "-h: Human-readable sizes." "$(ex "gnu" "gnu -a | bsd -h")"
check "no flags, or none known"                "none none none" "$(ex "gnu" "gnu x") $(ex "gnu" "gnu --zzz") $(ex "nopage" "nopage -x")"

section "symbol tips (_ghost_symbol_tip)"
for s in ${(k)_GHOST_SYMBOLS}; do
  check "every symbol has a tip that names it: $s" yes "$(yes_if test "${${_GHOST_SYMBOLS[$s]}[1,$#s]}" = "$s")"
done
check "2>&1 is one symbol"                     "${_GHOST_SYMBOLS[2>&1]}" "$(_ghost_symbol_tip "make 2>&1")"
check "an escaped * isn't a wildcard"          no "$(yes_if _ghost_symbol_tip 'echo \*')"

section "all sources together (_ghost_backend)"
backend() { print -r -- "$1" | _ghost_backend }
check "works without the history plugin"       "" "$(backend "zzz")"
_awa_history_suggest() { [[ "gnu -la | bsd -h" == "$1"* && $1 != "gnu -la | bsd -h" ]] && print -r -- "gnu -la | bsd -h" }
check "history, described by its flags"        "gnu -la | bsd -h${TAB}-h: Human-readable sizes." "$(backend "gnu")"
check "a tip goes above the flags" \
      "gnu -la | bsd -h${TAB}${_GHOST_SYMBOLS[|]}${GHOST_DESC_SEP}-h: Human-readable sizes." "$(backend "gnu -la |")"
unfunction _awa_history_suggest
check "only a tip"                             "x |${TAB}${_GHOST_SYMBOLS[|]}" "$(backend "x |")"
check "a complete flag is described"           "gnu -l${TAB}-l: long format" "$(backend "gnu -l")"

summary
