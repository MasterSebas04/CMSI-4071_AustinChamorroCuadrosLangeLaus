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

source "$AWA_CODE/awa.plugin.zsh"
