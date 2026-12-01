# async-ghost.plugin.zsh
# AWA's ghost-text autocomplete (TAS) for zsh.
# As you type, a suggestion is looked up in the background (man-page flags,
# then your command history) and drawn as gray text after the cursor, with a
# short description below the prompt. Typing is never blocked. The sources
# are in _ghost_backend.
#
#   source /path/to/async-ghost.plugin.zsh
#
# Accept the suggestion with the Right arrow.

zmodload zsh/system 2>/dev/null   # for sysopen / fd handling

typeset -g GHOST_SUGGESTION=""     # the full suggested line
typeset -g GHOST_DESC=""           # its description (shown below the prompt)
typeset -g GHOST_FD=""             # read end of the worker pipe
typeset -g GHOST_PID=""            # current worker pid
typeset -g GHOST_MINLEN=2          # don't suggest under this many chars

# --- man page flags --------------------------------------------------------
# Print "flag<TAB>description" for each option documented in a man page.
_ghost_man_flags() {
  MANWIDTH=200 man "$1" 2>/dev/null | col -bx | awk '
    /^ {3,8}-/ {                         # indented line starting with a flag
      if (flag != "") print flag "\t" desc
      line = $0; sub(/^ +/, "", line)
      if (match(line, /  +/)) { flag = substr(line, 1, RSTART-1); desc = substr(line, RSTART+RLENGTH) }
      else { flag = line; desc = "" }
      next
    }
    flag != "" && desc == "" && /^ {8,}[^ -]/ { d = $0; sub(/^ +/, "", d); desc = d; next }
    END { if (flag != "") print flag "\t" desc }
  '
}

# If the last word being typed is a partial flag, complete it from the man
# page. Parsed flags are cached per command, since the backend runs in a
# subshell and can't keep them in memory between keystrokes.
# Commands that run another command. The value lists the wrapper's options
# that take a separate argument (e.g. `sudo -u root ls`), so that argument
# isn't mistaken for the command. A leading "#N" means the wrapper also takes
# N plain arguments before the command (`timeout 5 curl`).
typeset -gA _GHOST_WRAPPERS=(
  sudo    "-u -g -C -D -h -p -r -t -U -T --user --group --chdir --host --prompt --role --type --other-user --command-timeout"
  doas    "-u -C"
  env     "-u -C -S --unset --chdir --split-string"
  nice    "-n --adjustment"
  nohup   ""
  time    "-f -o --format --output"
  command ""
  builtin ""
  exec    "-a"
  noglob  ""
  xargs   "-a -d -E -I -L -n -P -s --arg-file --delimiter --max-args --max-procs --max-chars"
  watch   "-n -d --interval"
  timeout "#1 -s -k --signal --kill-after"
)

_ghost_from_man() {
  local buf=$1
  local -a words=(${(z)buf})
  local last=${words[-1]}
  [[ $buf == *' ' || $last != -* ]] && return 1

  # Pipelines and lists: only the command after the last |, ||, &&, ; or &
  # matters (`ls | grep --ign` completes from grep's page).
  local i
  for (( i = $#words; i > 0; i-- )); do
    [[ ${words[i]} == ('|'|'||'|'&&'|';'|'&'|'|&') ]] && { words=(${words[i+1,-1]}); break; }
  done

  # Wrappers: skip `sudo`, `env FOO=1`, `time`, ... and their own options to
  # reach the real command (`sudo -u root ls --al` completes from ls's page).
  # If nothing follows the wrapper but the flag being typed, the flag belongs
  # to the wrapper itself (`sudo --pre` completes from sudo's page).
  local w j n
  i=1
  while (( i < $#words )); do
    w=${words[i]}
    if [[ $w == [[:alpha:]_]*=* && ${w%%=*} != *[^[:alnum:]_]* ]]; then
      (( i++ )); continue                       # FOO=bar before a command
    fi
    (( ${+_GHOST_WRAPPERS[$w]} )) || break
    local -a takes=(${=_GHOST_WRAPPERS[$w]})
    n=0; [[ ${takes[1]} == '#'* ]] && n=${takes[1]#'#'}
    j=$(( i + 1 ))
    while (( j < $#words )); do
      if [[ ${words[j]} == --* && ${words[j]} == *=* ]]; then (( j++ ))        # --user=root
      elif [[ ${words[j]} == -* ]]; then
        (( ${takes[(Ie)${words[j]}]} )) && (( j++ ))                          # -u root
        (( j++ ))
      elif [[ $w == env && ${words[j]} == *=* ]]; then (( j++ ))               # env FOO=1
      elif (( n > 0 )); then (( n--, j++ ))                                    # timeout 5
      else break
      fi
    done
    (( j < $#words )) || break                  # the flag is the wrapper's own
    i=$j
  done
  words=(${words[i,-1]})
  (( $#words >= 2 )) || return 1
  local cmd=${words[1]}

  # Subcommands have their own man page named "cmd-sub" (git-commit,
  # docker-container-ls). Walk the words before the flag and extend the page
  # name while such a page exists, stopping at the first flag or argument.
  local dir=${XDG_CACHE_HOME:-$HOME/.cache}/async-ghost
  local page=$cmd
  for w in ${words[2,-2]}; do
    # Only plain names; stop at flags, paths, quotes, $vars, etc.
    [[ $w == [[:alnum:]]* && $w != *[^[:alnum:]._-]* ]] || break
    if [[ -s $dir/$page-$w.flags ]] || man -w "$page-$w" &>/dev/null; then
      page=$page-$w
    else
      break
    fi
  done

  local cache=$dir/$page.flags
  [[ -s $cache ]] || { mkdir -p ${cache:h}; _ghost_man_flags $page > $cache; }

  local flag desc f
  while IFS=$'\t' read -r flag desc; do
    for f in ${(s:, :)flag}; do          # "-a, --all" -> "-a" "--all"
      f=${f%%[= \[]*}                    # "--block-size=SIZE" -> "--block-size"
      if [[ $f == "$last"* && $f != "$last" ]]; then
        print -r -- "${buf%$last}$f"$'\t'"${desc%%.  *}"   # first sentence only
        return 0
      fi
    done
  done < $cache
  return 1
}

# ---------------------------------------------------------------------------
# THE BACKEND — runs in a background subshell for every change to the line.
# It receives the current buffer on stdin and prints one line,
# "full command<TAB>description", where the command begins with that buffer.
# Printing nothing means no suggestion. Sources are tried in order; the first
# one with an answer wins.
# ---------------------------------------------------------------------------
_ghost_backend() {
  local buf
  IFS= read -r buf

  _ghost_from_man "$buf" && return # flag suggestions parsed from the man page

  # Past commands from the SQLite history (awa-history.plugin.zsh, if loaded).
  (( $+functions[_awa_history_suggest] )) && _awa_history_suggest "$buf" && return

  # no match -> print nothing -> no ghost text
}

# --- draw / clear ----------------------------------------------------------
_ghost_show() {
  local suggestion=$1 desc=$2
  if [[ -z $suggestion || $suggestion != "$BUFFER"* || $suggestion == "$BUFFER" ]]; then
    [[ -n $GHOST_SUGGESTION ]] && zle -M ""   # clear the description line
    POSTDISPLAY=""
    region_highlight=("${(@)region_highlight:#*memo=ghost*}")
    GHOST_SUGGESTION=""
    return
  fi
  GHOST_SUGGESTION=$suggestion                 # only the command gets accepted
  POSTDISPLAY=${suggestion#$BUFFER}            # only the untyped tail
  # POSTDISPLAY positions are counted from the start of BUFFER.
  local start=$#BUFFER end=$(( $#BUFFER + $#POSTDISPLAY ))
  region_highlight=("${(@)region_highlight:#*memo=ghost*}")
  region_highlight+=("$start $end fg=8 memo=ghost")
  # The description goes on the line below the prompt. It can't go in
  # POSTDISPLAY: ZLE draws a newline there as the two characters "\n".
  [[ $# -ge 2 ]] && GHOST_DESC=$desc           # no 2nd arg: keep the old one
  zle -M "${GHOST_DESC:+# $GHOST_DESC}"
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
  exec {fd}<&-
  [[ $fd == $GHOST_FD ]] && GHOST_FD=""
  GHOST_PID=""
  # backend prints "command<TAB>description"; split on the first tab
  _ghost_show "${result%%$'\t'*}" "${result#*$'\t'}"
  zle -R                                       # draw it now, not at the next key
}
zle -N _ghost_on_ready                         # must be a widget for zle -F -w

# --- kick off a fetch for the current buffer -------------------------------
_ghost_fetch() {
  _ghost_cancel                                # one request at a time

  if (( $#BUFFER < GHOST_MINLEN )); then
    _ghost_show ""                             # too short: clear
    return
  fi

  # Run the backend in the background; ZLE watches its output for the reply.
  local readfd
  exec {readfd}< <(print -r -- "$BUFFER" | _ghost_backend)
  GHOST_FD=$readfd
  # PID of the <(...) worker. Not $!: that's the user's last `cmd &` job, so
  # cancelling would kill it (or, with no job yet, run `kill ""`).
  # procsubstpid needs zsh 5.9+; on older zsh we just don't kill the worker
  # (closing the fd is enough, it dies on its next write).
  GHOST_PID=${sysparams[procsubstpid]:-}
  zle -F -w "$readfd" _ghost_on_ready          # wake ZLE when data arrives (as a widget)
}

# --- react to ANY change to the line -----------------------------------------
# ZLE runs line-pre-redraw hooks after every key, before drawing. Comparing
# BUFFER with the line the suggestion was made for catches every kind of edit:
# typing, Backspace, Ctrl-U, Ctrl-W, Up/Down history, paste, Tab completion,
# Ctrl-R, and widgets from other plugins. (Wrapping individual widgets missed
# all but the three we wrapped, which left stale suggestions on screen that
# Right arrow would then accept.) No widgets are wrapped, so this can't clash
# with keycatch or zsh-autosuggestions, in any load order.
typeset -g GHOST_BUFFER=""          # the line the current suggestion/request is for
_ghost_on_change() {
  [[ $BUFFER == "$GHOST_BUFFER" ]] && return   # nothing changed (e.g. our own redraw)
  GHOST_BUFFER=$BUFFER
  # Keep the suggestion if it still extends the new line (you typed what it
  # predicted), so it doesn't flicker; otherwise it's cleared right away.
  if (( $#BUFFER >= GHOST_MINLEN )); then
    _ghost_show "$GHOST_SUGGESTION"
  else
    _ghost_show ""
  fi
  _ghost_fetch                                 # fresh request for the new line
}
zle -N _ghost_on_change
autoload -Uz add-zle-hook-widget
add-zle-hook-widget line-pre-redraw _ghost_on_change

# --- accept the suggestion -------------------------------------------------
# Right arrow: take the suggestion if one is showing and the cursor is at the
# end of the line; otherwise behave like a normal Right arrow.
_ghost_accept() {
  if [[ -z $GHOST_SUGGESTION ]] || (( CURSOR < $#BUFFER )); then
    zle forward-char
    return
  fi
  BUFFER=$GHOST_SUGGESTION; CURSOR=$#BUFFER
  _ghost_cancel
  _ghost_show ""
}
zle -N _ghost_accept
bindkey '^[[C' _ghost_accept                   # Right arrow accepts

# Clear ghost state when a line is accepted.
_ghost_reset() {
  _ghost_cancel
  [[ -n $GHOST_SUGGESTION ]] && zle -M ""      # don't leave the description behind
  POSTDISPLAY=""; GHOST_SUGGESTION=""; GHOST_DESC=""; GHOST_BUFFER=""
}
add-zle-hook-widget line-finish _ghost_reset

print -r -- "async-ghost: loaded."