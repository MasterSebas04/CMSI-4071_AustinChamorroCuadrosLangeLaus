# .zshrc for awa-shell: a plain zsh with only the AWA plugins.
# Nothing else is loaded, so any ghost text you see comes from AWA.

unset ZDOTDIR                  # shells started from inside here act normally again

# Basic shell settings (these are zsh built-ins, not plugins).
HISTFILE=~/.zsh_history HISTSIZE=10000 SAVEHIST=10000
setopt share_history hist_ignore_dups
bindkey -e                                     # emacs keys, like the Manjaro config
bindkey '^[[H' beginning-of-line '^[[F' end-of-line '^[[3~' delete-char
autoload -Uz compinit && compinit -d ~/.cache/zcompdump-awa   # Tab completion

PROMPT='%F{cyan}awa%f %~ %# '

# `cargo install` puts awa-client (used by Ctrl-X e) in ~/.cargo/bin.
typeset -U path                                # no duplicate entries
[[ -d ~/.cargo/bin ]] && path=(~/.cargo/bin $path)

# Flag hints ("# try -l ...") are always on in awa-shell, even if
# GHOST_FLAG_HINTS=0 was set in the environment it was started from.
GHOST_FLAG_HINTS=1

source "$AWA_CODE/awa.plugin.zsh"
