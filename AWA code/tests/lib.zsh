# tests/lib.zsh
# Shared helpers for the AWA test files. Each test file sources this first.
#
# Every test run gets its own temporary folder, so tests never touch your real
# history database, man-page cache or keystroke log.

typeset -g AWA_CODE=${${(%):-%x}:A:h:h}       # the "AWA code" folder
typeset -gi PASS=0 FAIL=0 BUGS=0 FIXED=0

typeset -g T=$(mktemp -d "${TMPDIR:-/tmp}/awa-test.XXXXXX")
export AWA_DIR=$T/awa XDG_CACHE_HOME=$T/cache XDG_STATE_HOME=$T/state KEYCATCH_LOG=$T/keys.log
export AWA_IMPORT_HISTORY=0                  # never import your real zsh history
export AWA_MODEL_COMPLETE=0                  # no model suggestions (slow, and different every time)
trap 'rm -rf "$T"' EXIT

# check NAME EXPECTED ACTUAL
check() {
  if [[ $3 == "$2" ]]; then
    (( PASS++ )); print -r -- "  ok     $1"
  else
    (( FAIL++ )); print -r -- "  FAIL   $1"
    print -r -- "         expected: ${(q+)2}"
    print -r -- "         got:      ${(q+)3}"
  fi
}

# known_bug NAME EXPECTED ACTUAL
# A test for a bug that isn't fixed yet. It doesn't fail the run; if it starts
# passing, the bug was fixed and the test should be changed to `check`.
known_bug() {
  if [[ $3 == "$2" ]]; then
    (( FIXED++ )); print -r -- "  FIXED  $1  (passes now: change known_bug to check)"
  else
    (( BUGS++ )); print -r -- "  bug    $1"
  fi
}

# yes_if CONDITION...  ->  prints "yes" or "no", for checking true/false things
yes_if() { "$@" && print yes || print no }

section() { print -r -- $'\n'"$1" }

summary() {
  print -r -- $'\n'"$PASS passed, $FAIL failed, $BUGS known bugs${FIXED:+, $FIXED fixed}" | sed 's/, 0 fixed//'
  (( FAIL == 0 ))
}
