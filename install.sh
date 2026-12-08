#!/usr/bin/env bash
# install.sh: set up AWA (Autocomplete Without Amnesia) for your zsh.
#
#   ./install.sh               check, build, set up the model, add AWA to ~/.zshrc (asks first)
#   ./install.sh --yes         same, without asking
#   ./install.sh --no-client   skip building awa-client (Ctrl-X e then only uses rules / saved answers)
#   ./install.sh --no-model    skip the Ollama model step
#   ./install.sh --uninstall   remove what this script added (asks before deleting your history)
#
# What it changes, and nothing else:
#   - builds awa-client with cargo        -> ~/.cargo/bin/awa-client
#   - registers the model with Ollama     -> `ollama create awa-explain` (only if missing)
#   - downloads the autocomplete model    -> `ollama pull qwen2.5-coder:0.5b-base` (asks; ~500 MB)
#   - adds one marked block to ~/.zshrc   -> between "# >>> awa >>>" and "# <<< awa <<<"
#   - checks the flag hint data (AWA code/data) -> offers to rebuild it if missing
# It never installs system packages or uses sudo: for anything missing it
# prints the command to run.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PLUGIN="$ROOT/AWA code/awa.plugin.zsh"
CLIENT_DIR="$ROOT/awa-client"
MODEL_DIR="$ROOT/senior_proj_model_train/ollama"
MODEL=${AWA_MODEL:-awa-explain}
COMPLETE_MODEL=${AWA_COMPLETE_MODEL:-qwen2.5-coder:0.5b-base}
ZSHRC="${ZDOTDIR:-$HOME}/.zshrc"
MARK_BEGIN="# >>> awa >>>"
MARK_END="# <<< awa <<<"

YES=0 DO_CLIENT=1 DO_MODEL=1 UNINSTALL=0
for arg in "$@"; do
  case $arg in
    -y|--yes)     YES=1 ;;
    --no-client)  DO_CLIENT=0 ;;
    --no-model)   DO_MODEL=0 ;;
    --uninstall)  UNINSTALL=1 ;;
    -h|--help)    sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "install.sh: unknown option: $arg (see --help)" >&2; exit 2 ;;
  esac
done

# --- output helpers ----------------------------------------------------------------
if [[ -t 1 ]]; then G=$'\e[32m' R=$'\e[31m' Y=$'\e[33m' B=$'\e[1m' N=$'\e[0m'; else G= R= Y= B= N=; fi
ok()   { echo "  ${G}✓${N} $*"; }
bad()  { echo "  ${R}✗${N} $*"; PROBLEMS=$((PROBLEMS + 1)); }
warn() { echo "  ${Y}!${N} $*"; }
step() { echo; echo "${B}$*${N}"; }
PROBLEMS=0

# ask "question"  ->  0 for yes. --yes answers yes; no terminal answers no.
ask() {
  (( YES )) && return 0
  [[ -t 0 ]] || return 1
  local reply
  read -r -p "  $1 [y/N] " reply
  [[ $reply == [yY]* ]]
}

# The command that installs package $1 on this system, for messages.
pkg_cmd() {
  if command -v pacman >/dev/null; then echo "sudo pacman -S $1"
  elif command -v apt >/dev/null;  then echo "sudo apt install $1"
  elif command -v dnf >/dev/null;  then echo "sudo dnf install $1"
  elif command -v brew >/dev/null; then echo "brew install $1"
  else echo "install $1 with your package manager"
  fi
}

# version_ge "5.9" "5.8"  ->  0 if the first is at least the second
version_ge() { [[ $(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1) == "$2" ]]; }

remove_block() {
  [[ -f $ZSHRC ]] || return 0
  grep -qF "$MARK_BEGIN" "$ZSHRC" || return 0
  cp -p "$ZSHRC" "$ZSHRC.awa-backup"
  # Drop the block, and the blank line install added just before it.
  awk -v b="$MARK_BEGIN" -v e="$MARK_END" '
    $0 == b {skip = 1; held = 0; next}
    $0 == e {skip = 0; next}
    skip    {next}
    held    {print ""; held = 0}
    $0 == "" {held = 1; next}
    {print}
    END     {if (held) print ""}' "$ZSHRC.awa-backup" > "$ZSHRC"
}

# --- uninstall -------------------------------------------------------------------
if (( UNINSTALL )); then
  step "Removing AWA"
  if [[ -f $ZSHRC ]] && grep -qF "$MARK_BEGIN" "$ZSHRC"; then
    remove_block && ok "removed the AWA block from $ZSHRC (backup: $ZSHRC.awa-backup)"
  else
    ok "no AWA block in $ZSHRC"
  fi
  if command -v cargo >/dev/null && cargo install --list 2>/dev/null | grep -q '^awa-client '; then
    cargo uninstall awa-client >/dev/null 2>&1 && ok "uninstalled awa-client"
  fi
  DATA="${XDG_DATA_HOME:-$HOME/.local/share}/awa"
  if [[ -d $DATA ]]; then
    if ask "Also delete your AWA history and saved explanations ($DATA)?"; then
      rm -rf "$DATA" && ok "deleted $DATA"
    else
      ok "kept $DATA"
    fi
  fi
  rm -rf "${XDG_CACHE_HOME:-$HOME/.cache}/async-ghost" && ok "cleared the man-page cache"
  echo
  echo "  The Ollama model was left in place. Remove it with: ollama rm $MODEL"
  echo "  Open a new terminal to finish."
  exit 0
fi

echo "${B}Installing AWA${N} from $ROOT"

# --- 1. requirements ---------------------------------------------------------------
step "1. Checking requirements"
[[ -f $PLUGIN ]] || { bad "can't find $PLUGIN: run this from the AWA repository"; exit 1; }

if command -v zsh >/dev/null; then
  zv=$(zsh -c 'echo $ZSH_VERSION')
  if version_ge "$zv" 5.8; then ok "zsh $zv"; else bad "zsh $zv is too old (need 5.8+): $(pkg_cmd zsh)"; fi
else
  bad "zsh not found: $(pkg_cmd zsh)"
fi

if command -v sqlite3 >/dev/null; then
  sv=$(sqlite3 --version | awk '{print $1}')
  if version_ge "$sv" 3.37; then ok "sqlite3 $sv"; else bad "sqlite3 $sv is too old (need 3.37+)"; fi
else
  bad "sqlite3 not found (needed for history): $(pkg_cmd sqlite)"
fi

for tool in man col awk; do
  if command -v $tool >/dev/null; then ok "$tool"
  else
    case $tool in
      col) warn "col not found: flag suggestions won't work ($(pkg_cmd bsdextrautils) on Debian/Ubuntu, util-linux elsewhere)" ;;
      man) warn "man not found: flag suggestions won't work ($(pkg_cmd man-db))" ;;
      *)   bad "$tool not found" ;;
    esac
  fi
done

if [[ -f $ZSHRC ]] && grep -q 'zsh-autosuggestions' "$ZSHRC"; then
  warn "your .zshrc loads zsh-autosuggestions, which also draws gray text and will fight with AWA;"
  warn "turn it off, or try AWA alone with: \"$ROOT/AWA code/awa-shell\""
fi

# Flag hints ("# try -l: use a long listing format") need these two tables.
HINTS_DIR="$ROOT/AWA code/data"
hints_ok() { [[ -s "$HINTS_DIR/flag-hints.tsv" && -s "$HINTS_DIR/flag-pairs.tsv" ]]; }
if hints_ok; then
  ok "flag hint data ($(($(grep -vc '^#' "$HINTS_DIR/flag-hints.tsv"))) flags for $(grep -v '^#' "$HINTS_DIR/flag-hints.tsv" | cut -f1 | sort -u | wc -l | tr -d ' ') commands)"
elif ! command -v python3 >/dev/null; then
  bad "flag hint data is missing and python3 isn't installed to rebuild it: $(pkg_cmd python3)"
elif ask "Flag hint data is missing. Rebuild it now (downloads ~4 MB)?"; then
  if python3 -I "$HINTS_DIR/build_flag_hints.py" 2>/dev/null && hints_ok; then ok "rebuilt the flag hint data"
  else bad "couldn't rebuild the flag hint data: run python3 \"$HINTS_DIR/build_flag_hints.py\" to see why"; fi
else
  bad "flag hint data is missing: AWA works, but without flag hints"
fi

# --- 2. awa-client -----------------------------------------------------------------
step "2. awa-client (the Rust client Ctrl-X e uses to ask the model)"
if (( ! DO_CLIENT )); then
  warn "skipped (--no-client)"
elif ! command -v cargo >/dev/null; then
  bad "cargo not found: install Rust from https://rustup.rs, then run this again"
else
  echo "  building... (the first build takes a minute)"
  if cargo install --quiet --path "$CLIENT_DIR" 2>"$ROOT/.install-cargo.log"; then
    rm -f "$ROOT/.install-cargo.log"
    ok "installed ~/.cargo/bin/awa-client"
  else
    bad "build failed; details in $ROOT/.install-cargo.log"
    grep -q 'edition' "$ROOT/.install-cargo.log" 2>/dev/null &&
      warn "your Rust is too old for this project's edition: run \`rustup update\`"
  fi
fi

# --- 3. the model ------------------------------------------------------------------
step "3. The $MODEL model (Ollama)"
if (( ! DO_MODEL )); then
  warn "skipped (--no-model)"
elif ! command -v ollama >/dev/null; then
  bad "Ollama not found: $(pkg_cmd ollama), or see https://ollama.com/download"
elif ! ollama list >/dev/null 2>&1; then
  bad "Ollama isn't running: start it with \`ollama serve\` (or its desktop app), then run this again"
elif ollama list 2>/dev/null | awk 'NR > 1 {print $1}' | grep -qE "^$MODEL(:latest)?\$"; then
  ok "$MODEL is already registered"
else
  gguf="$MODEL_DIR/awa-explain.gguf"
  if [[ ! -f $gguf ]]; then
    bad "model file missing: $gguf"
  elif head -c 40 "$gguf" | grep -q 'git-lfs'; then
    bad "the model file is only a Git LFS pointer: run \`git lfs pull\` in $ROOT, then run this again"
  else
    echo "  registering $MODEL with Ollama (copies ~1.6 GB)..."
    if (cd "$MODEL_DIR" && ollama create "$MODEL" -f Modelfile >/dev/null); then
      ok "registered $MODEL"
    else
      bad "ollama create failed"
    fi
  fi
fi

# The small general model that finishes commands when history has no answer.
if (( DO_MODEL )) && command -v ollama >/dev/null && ollama list >/dev/null 2>&1; then
  if ollama list 2>/dev/null | awk 'NR > 1 {print $1}' | grep -qxF "$COMPLETE_MODEL"; then
    ok "$COMPLETE_MODEL (autocomplete) is already downloaded"
  elif ask "Download $COMPLETE_MODEL for model autocomplete (~500 MB)?"; then
    echo "  downloading $COMPLETE_MODEL..."
    if ollama pull "$COMPLETE_MODEL" >/dev/null 2>&1; then ok "downloaded $COMPLETE_MODEL"
    else bad "ollama pull $COMPLETE_MODEL failed"; fi
  else
    warn "skipped: suggestions will come from history and man pages only"
    warn "(later: ollama pull $COMPLETE_MODEL)"
  fi
fi

# --- 4. ~/.zshrc -------------------------------------------------------------------
step "4. Loading AWA in zsh"
BLOCK="$MARK_BEGIN
# AWA: Autocomplete Without Amnesia. Added by $ROOT/install.sh
# (remove with: $ROOT/install.sh --uninstall)
[[ -d ~/.cargo/bin ]] && path=(~/.cargo/bin \$path)
source \"$PLUGIN\"
$MARK_END"

if [[ -f $ZSHRC ]] && grep -qF "$MARK_BEGIN" "$ZSHRC"; then
  if grep -qF "source \"$PLUGIN\"" "$ZSHRC"; then
    ok "already in $ZSHRC"
  else
    remove_block                                  # an old block from another location
    printf '\n%s\n' "$BLOCK" >> "$ZSHRC"
    ok "updated the AWA block in $ZSHRC (backup: $ZSHRC.awa-backup)"
  fi
elif ask "Add AWA to $ZSHRC?"; then
  [[ -f $ZSHRC ]] && cp -p "$ZSHRC" "$ZSHRC.awa-backup"
  printf '\n%s\n' "$BLOCK" >> "$ZSHRC"
  ok "added to $ZSHRC${ZSHRC:+ (backup: $ZSHRC.awa-backup)}"
else
  warn "not added. To load AWA yourself, add this to $ZSHRC:"
  echo "      source \"$PLUGIN\""
  echo "    or try it without touching your setup: \"$ROOT/AWA code/awa-shell\""
fi

# --- done --------------------------------------------------------------------------
echo
if (( PROBLEMS )); then
  echo "${Y}Done, with $PROBLEMS problem(s) above.${N} AWA still works without the model;"
  echo "fix those and run ./install.sh again (it's safe to re-run)."
else
  echo "${G}Done.${N} Open a new terminal. Your zsh history is imported on the first start."
fi
echo "  Accept a suggestion: Right arrow    Explain a command: Ctrl-X then e"
