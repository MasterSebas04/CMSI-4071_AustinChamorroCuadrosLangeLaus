# tests/run.zsh
# Runs every AWA test file. From anywhere:
#
#   zsh "AWA code/tests/run.zsh"            all tests
#   zsh "AWA code/tests/run.zsh" terminal   only files whose name contains "terminal"
#
# Exits non-zero if any test failed. "known bugs" don't count as failures.

local dir=${0:A:h} f rc=0
for f in $dir/test_*${1}*.zsh; do
  print -P "%B== ${f:t}%b"
  zsh -f "$f" || rc=1
  print
done
exit $rc
