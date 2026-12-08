# Hidden setup shared by the AWA feature videos: a throwaway AWA in /tmp/awa-video.
# Usage (inside a video): source _setup.zsh  (then `title "..."` before each feature)
# AWA_VIDEO_KEEP=1 (used by the "new shell" in the memory video) keeps the
# same throwaway AWA instead of wiping it.
[[ -n $AWA_VIDEO_KEEP ]] || rm -rf /tmp/awa-video
mkdir -p /tmp/awa-video/project && cd /tmp/awa-video/project
export AWA_DIR=/tmp/awa-video/awa AWA_IMPORT_HISTORY=0 KEYCATCH_LOG=/tmp/awa-video/keys.log
export AWA_MODEL_COMPLETE=${AWA_MODEL_COMPLETE:-0}     # only the model video turns this on
path=(~/.cargo/bin $path)
source ~/github-classroom/CMSI-4071_AustinChamorroCuadrosLangeLaus/AWA\ code/awa.plugin.zsh >/dev/null
# The feature's heading is part of the prompt (yellow, above it), so zsh
# always redraws heading and prompt together; printing it separately let the
# prompt be drawn over it after a description line had been shown.
setopt prompt_subst
AWA_HEAD=""                                   # set by title; empty = no heading
PROMPT='${AWA_HEAD}%F{cyan}awa%f %1~ %# '
title() { AWA_HEAD="%F{yellow}%B▶ $*%b%f"$'\n\n'; clear }
