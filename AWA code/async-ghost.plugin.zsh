# async-ghost.plugin.zsh
# Minimal async ghost-text demo for zsh.
# Type at the prompt; after a simulated delay, ghost text appears WITHOUT
# blocking your typing. The suggestion is whatever _ghost_backend prints —
# edit that one function to test any text you want.
#
#   source /path/to/async-ghost.plugin.zsh
#
# Accept the suggestion with the Right arrow.

zmodload zsh/system 2>/dev/null   # for sysopen / fd handling

typeset -g GHOST_SUGGESTION=""     # the full suggested line
typeset -g GHOST_FD=""             # read end of the worker pipe
typeset -g GHOST_PID=""            # current worker pid
typeset -g GHOST_MINLEN=2          # don't suggest under this many chars

# ---------------------------------------------------------------------------
# THE BACKEND — change this to whatever you want.
# It receives the current buffer on stdin and must print a FULL line that
# begins with that buffer (or print nothing for "no suggestion").
# The `sleep` fakes model latency so you can see the async behavior.
# ---------------------------------------------------------------------------
_ghost_backend() {
  local buf
  IFS= read -r buf
  sleep 0.4                        # pretend this is a slow model call

  # Suggestion table. Entries come in pairs: a full command, then on the next
  # line a description of what it does. The command is offered as ghost text
  # whenever what you've typed is a prefix of it; the description is shown on
  # the line below. Use "" for no description. Add more pairs freely.
  local -a candidates=(
    "ls -la"
      "long listing, including hidden files"
    "ls -lh"
      "long listing with human-readable sizes"
    "ls -la ~/Downloads"
      "everything in your Downloads folder"
  )

  local cmd desc
  for cmd desc in "${candidates[@]}"; do     # take two elements per loop
    if [[ $cmd == "$buf"* && $cmd != "$buf" ]]; then
      print -r -- "$cmd"$'\t'"$desc"         # tab separates command from description
      return                                 # first matching candidate wins
    fi
  done
  # no match -> print nothing -> no ghost text
}

# --- draw / clear ----------------------------------------------------------
_ghost_show() {
  local suggestion=$1 desc=$2
  if [[ -z $suggestion || $suggestion != "$BUFFER"* || $suggestion == "$BUFFER" ]]; then
    POSTDISPLAY=""
    region_highlight=("${(@)region_highlight:#*memo=ghost*}")
    GHOST_SUGGESTION=""
    return
  fi
  GHOST_SUGGESTION=$suggestion                 # only the command gets accepted
  local tail=${suggestion#$BUFFER}             # only the untyped tail
  local hint=""
  [[ -n $desc ]] && hint=$'\n'"# $desc"        # description on its own line
  POSTDISPLAY=$tail$hint
  # POSTDISPLAY positions are counted from the start of BUFFER.
  local start=$#BUFFER
  local mid=$(( start + $#tail )) end=$(( start + $#tail + $#hint ))
  region_highlight=("${(@)region_highlight:#*memo=ghost*}")
  region_highlight+=("$start $mid fg=8 memo=ghost")
  [[ -n $hint ]] && region_highlight+=("$mid $end fg=6,italic memo=ghost")
  zle -R                                       # force a redraw now
}

# --- cancel any in-flight worker -------------------------------------------
_ghost_cancel() {
  if [[ -n $GHOST_FD ]]; then
    zle -F "$GHOST_FD" 2>/dev/null             # remove the fd handler
    exec {GHOST_FD}<&- 2>/dev/null             # close our read end
    GHOST_FD=""
  fi
  if [[ -n $GHOST_PID ]]; then
    kill "$GHOST_PID" 2>/dev/null
    GHOST_PID=""
  fi
}

# --- this runs when the worker's pipe becomes readable ---------------------
# zle -F calls it with the fd as $1. We read the result and draw it.
_ghost_on_ready() {
  local fd=$1
  local result
  IFS= read -r -u "$fd" result
  # clean up the handler + fd
  zle -F "$fd" 2>/dev/null
  exec {fd}<&- 2>/dev/null
  [[ $fd == $GHOST_FD ]] && GHOST_FD=""
  GHOST_PID=""
  # backend prints "command<TAB>description"; split on the first tab
  _ghost_show "${result%%$'\t'*}" "${result#*$'\t'}"
}
zle -N _ghost_on_ready                         # must be a widget for zle -F -w

# --- kick off a fetch for the current buffer -------------------------------
_ghost_fetch() {
  _ghost_cancel                                # one request at a time

  if (( $#BUFFER < GHOST_MINLEN )); then
    _ghost_show ""                             # too short: clear
    return
  fi

  # Create a pipe: worker writes to the write end, ZLE watches the read end.
  local -a pipe
  local readfd
  # Use a coproc-style pipe via process substitution into a background job.
  exec {readfd}< <(print -r -- "$BUFFER" | _ghost_backend)
  GHOST_FD=$readfd
  GHOST_PID=$!                                 # pid of the bg pipeline
  zle -F -w "$readfd" _ghost_on_ready          # wake ZLE when data arrives (as a widget)
}

# --- widget wrappers: redraw instantly, then fetch -------------------------
_ghost_edit() {
  zle .${WIDGET#_ghost_w_}                     # run the real builtin first
  _ghost_show ""                               # clear stale ghost immediately
  _ghost_fetch                                 # start a fresh async request
}
for w in self-insert backward-delete-char delete-char; do
  eval "_ghost_w_$w() { _ghost_edit }"
  zle -N "$w" "_ghost_w_$w"
done

# --- accept the suggestion -------------------------------------------------
_ghost_accept() {
  [[ -n $GHOST_SUGGESTION ]] && { BUFFER=$GHOST_SUGGESTION; CURSOR=$#BUFFER; }
  _ghost_cancel
  _ghost_show ""
}
zle -N _ghost_accept
bindkey '^[[C' _ghost_accept                   # Right arrow accepts

# Clear ghost state when a line is accepted.
_ghost_reset() { _ghost_cancel; POSTDISPLAY=""; GHOST_SUGGESTION=""; }
autoload -Uz add-zle-hook-widget 2>/dev/null && \
  add-zle-hook-widget line-finish _ghost_reset

print -r -- "async-ghost: loaded. Type a couple of chars and wait ~0.4s."
