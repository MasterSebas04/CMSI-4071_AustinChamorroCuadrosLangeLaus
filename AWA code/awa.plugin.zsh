# awa.plugin.zsh
# Loads every AWA plugin in the right order, from wherever this file lives.
#
#   source "/path/to/AWA code/awa.plugin.zsh"
#
# Put that line in ~/.zshrc to load AWA in every new terminal.

() {
  local dir=$1 f
  for f in awa-history awa-explain awa-diagnostics async-ghost keycatch; do   # history must come first
    source "$dir/$f.plugin.zsh"
  done
} ${${(%):-%x}:A:h}    # the folder this file is in
