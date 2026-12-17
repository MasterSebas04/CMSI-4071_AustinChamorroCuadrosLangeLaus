#!/usr/bin/env bash
# Runs every test in the project. From anywhere:
#
#   ./run_tests.sh                  everything
#   ./run_tests.sh zsh rust         only these parts (zsh, rust, python, website)
#
# A part whose tools aren't installed is skipped, and the summary says so.
# Exits non-zero if any test failed. None of the tests need Ollama or the model.

cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
parts=("$@")
[ $# -eq 0 ] && parts=(zsh rust python website)
summary="" failed=0

# part NAME "WHAT IT NEEDS" "COMMAND THAT CHECKS FOR IT" COMMAND...
part() {
  local name=$1 needs=$2 check=$3; shift 3
  printf '\n======== %s\n' "$name"
  if ! eval "$check" >/dev/null 2>&1; then
    summary+="  skipped  $name (needs $needs)"$'\n'
  elif "$@"; then
    summary+="  passed   $name"$'\n'
  else
    summary+="  FAILED   $name"$'\n'; failed=1
  fi
}

for p in "${parts[@]}"; do
  case $p in
    zsh)     part zsh "zsh and sqlite3" "zsh --version && sqlite3 --version" zsh "AWA code/tests/run.zsh" ;;
    rust)    part rust "Rust" "cargo --version" cargo test --locked --manifest-path awa-client/Cargo.toml ;;
    python)  part python "pip install -r senior_proj_model_train/requirements-test.txt" \
               "python3 -c 'import pytest, yaml, numpy, matplotlib'" python3 -m pytest -q senior_proj_model_train/tests ;;
    website) part website "a working Node 20 or later" \
               "node -e 'process.exit(parseInt(process.versions.node) < 20 ? 1 : 0)'" node --test website/tests/*.test.mjs ;;
    *)       echo "unknown part: $p (choose from zsh, rust, python, website)"; exit 2 ;;
  esac
done

printf '\n======== summary\n%s' "$summary"
exit $failed
