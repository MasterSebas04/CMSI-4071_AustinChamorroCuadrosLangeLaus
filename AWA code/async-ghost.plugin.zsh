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
typeset -g GHOST_DESC_SEP=$'\x1f'  # splits a description into lines (one per flag)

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

# Which man page documents the flags in a command line? $@ is the line's
# words; the LAST word is the one being looked up (a flag), the rest are what
# comes before it. Sets REPLY to the page name (e.g. "git-commit") and returns
# 0, or returns 1 if there's no command to look up.
_ghost_man_page() {
  local -a words=("$@")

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
  # The command name becomes a cache file name and an argument to `man`, so
  # only plain names are allowed. A path uses its file name (/usr/bin/ls ->
  # ls, the same man page); anything else (../x, $var, a leading -) gets no
  # lookup rather than writing outside the cache folder or passing an option.
  cmd=${${(Q)cmd}:t}                            # "ls" or 'ls' -> ls, then the file name
  _ghost_plain_name $cmd || return 1

  # Subcommands have their own man page named "cmd-sub" (git-commit,
  # docker-container-ls). Walk the words before the flag and extend the page
  # name while such a page exists, stopping at the first flag or argument.
  local dir=${XDG_CACHE_HOME:-$HOME/.cache}/async-ghost
  local page=$cmd
  for w in ${words[2,-2]}; do
    # Only plain names; stop at flags, paths, quotes, $vars, etc.
    _ghost_plain_name $w || break
    if [[ -s $dir/$page-$w.flags ]] || man -w "$page-$w" &>/dev/null; then
      page=$page-$w
    else
      break
    fi
  done

  REPLY=$page
}

# Is $1 safe to use as a man page / cache file name? Letters and digits, then
# also . _ + - (g++, python3.12, git-commit); no /, no leading . or -.
_ghost_plain_name() {
  [[ $1 == [[:alnum:]]* && $1 != *[^[:alnum:]._+-]* ]]
}

# Path of the parsed-flags cache for man page $1, built on first use. Flags
# are cached per page, since the backend runs in a subshell and can't keep
# them in memory between keystrokes. Refuses unsafe names itself too, so no
# caller can write outside the cache folder by mistake.
_ghost_flags_file() {
  _ghost_plain_name $1 || { REPLY=""; return 1; }
  REPLY=${XDG_CACHE_HOME:-$HOME/.cache}/async-ghost/$1.flags
  [[ -s $REPLY ]] || { mkdir -p ${REPLY:h}; _ghost_man_flags $1 > $REPLY; }
}

# If the last word being typed is a partial flag, complete it from the man page.
_ghost_from_man() {
  local buf=$1 REPLY
  local -a words=(${(z)buf})
  local last=${words[-1]}
  [[ $buf == *' ' || $last != -* ]] && return 1
  _ghost_man_page "${words[@]}" || return 1
  _ghost_flags_file $REPLY || return 1

  local flag desc f
  while IFS=$'\t' read -r flag desc; do
    _ghost_flag_forms "$flag"
    for f in $reply; do
      if [[ $f == "$last"* && $f != "$last" ]]; then
        # The description names every form of the option, so learners see the
        # short and long spellings together: "-a, --all: do not ignore ...".
        print -r -- "${buf%$last}$f"$'\t'"${(j:, :)reply}: ${(j: :)${=${desc%%.  *}}}"
        return 0
      fi
    done
  done < $REPLY
  return 1
}

# The spellings of one option, from a man page's flag column, into $reply:
# "-a, --all" -> (-a --all); "-w, --width=COLS" -> (-w --width);
# "-U<n>, --unified=<n>" -> (-U --unified).
_ghost_flag_forms() {
  local f
  reply=()
  for f in ${(s:, :)1}; do
    f=${f%%[=<\[ ]*}                     # drop the value part
    [[ $f == -?* ]] && reply+=($f)
  done
}

# Explain the flags that suggestion $2 adds to what's typed ($1), from the man
# page, one per flag: "-l: use a long listing format", "-a: do not ignore
# entries starting with .". They're printed on one line, separated by the
# GHOST_DESC_SEP character, because the backend's reply must be a single line;
# _ghost_show puts each on its own line under the prompt. Bundled short flags
# are split (-la -> -l, -a). Flags the man page doesn't document are left out;
# prints nothing if none are found.
_ghost_explain_flags() {
  local buf=$1 suggestion=$2 REPLY
  local -a sw=(${(z)suggestion}) bw=(${(z)buf})
  # Words already typed in full aren't explained again: in `ls -l` -> `ls -la`
  # only "-la" is new (its word wasn't finished).
  local -i typed=$#bw
  [[ -n $buf && $buf != *[[:space:]] ]] && (( typed-- ))
  # Only the last command of a pipeline/list: that's the one whose page we use.
  local -i i start=1
  for (( i = $#sw; i > 0; i-- )); do
    [[ ${sw[i]} == ('|'|'||'|'&&'|';'|'&'|'|&') ]] && { start=$(( i + 1 )); break; }
  done
  (( start > typed + 1 )) || start=$(( typed + 1 ))
  local -a seg=(${sw[start,-1]}) flags=()
  for (( i = 1; i <= $#seg; i++ )); do [[ ${seg[i]} == -?* ]] && flags+=(${seg[i]%%=*}); done
  (( $#flags )) || return 1
  # The page: resolve from the command's words up to its first flag.
  local -a before=()
  for (( i = 1; i <= $#sw; i++ )); do
    [[ ${sw[i]} == -* && i -ge start ]] && break
    before+=("${sw[i]}")
  done
  _ghost_man_page "${before[@]}" - || return 1
  _ghost_flags_file $REPLY || return 1

  local -A known                        # flag -> first sentence of its description
  local -A forms                        # flag -> all its spellings, "-a, --all"
  local flag desc f
  while IFS=$'\t' read -r flag desc; do
    _ghost_flag_forms "$flag"
    for f in $reply; do
      [[ -n ${known[$f]} ]] && continue                 # first entry wins
      known[$f]=${(j: :)${=${desc%%.  *}}}              # 1st sentence, single spaces
      forms[$f]=${(j:, :)reply}
    done
  done < $REPLY

  local -a out=() look
  local c
  for f in $flags; do
    if [[ -n ${known[$f]} ]]; then look=($f)
    elif [[ $f == -[^-]?* ]]; then look=(); for c in ${(s::)${f#-}}; do look+=(-$c); done
    else continue
    fi
    for c in $look; do
      desc=${known[$c]}
      [[ -n $desc ]] && out+=("${forms[$c]}: $desc")      # "-a, --all: ..."
    done
  done
  out=(${(u)out})                       # each flag once
  (( $#out )) || return 1
  print -r -- ${(pj:$GHOST_DESC_SEP:)out}
}

# --- shell symbols ---------------------------------------------------------
# One-line tips for the symbols man pages don't explain: pipes, &&, redirects,
# wildcards. Shown right after one is typed, until the next word starts.
# Turn off with GHOST_SYMBOL_TIPS=0 (e.g. for experienced users).
typeset -g GHOST_SYMBOL_TIPS=${GHOST_SYMBOL_TIPS:-1}
typeset -gA _GHOST_SYMBOLS=(
  '|'     '| (pipe): sends the output of the command on its left into the command on its right, instead of to the screen'
  '|&'    '|& : like |, but sends error messages through the pipe too'
  '||'    '|| (or): runs the next command only if the one before it fails'
  '&&'    '&& (and): runs the next command only if the one before it succeeds'
  ';'     '; : runs the next command after this one, whether it succeeded or not'
  '&'     '& (background): starts the command in the background, so you get the prompt back right away'
  '>'     '> : writes the output into a file, replacing what was in it (>> adds to the end instead)'
  '>>'    '>> : adds the output to the end of a file, keeping what was already there'
  '<'     '< : uses a file as the command'"'"'s input, as if you typed its contents'
  '2>'    '2> : writes error messages into a file instead of the screen'
  '2>&1'  '2>&1 : sends error messages to the same place as the normal output'
  '&>'    '&> : writes both the output and error messages into a file'
  '*'     '* (wildcard): matches any characters in file names, e.g. *.txt means every file ending in .txt'
)

# Prints the tip for the symbol just typed at the end of $1, or returns 1.
_ghost_symbol_tip() {
  (( GHOST_SYMBOL_TIPS )) || return 1
  local -a words=(${(z)1})
  local last=${words[-1]} key=""
  if [[ $last == '2>&' || ( $last == 1 && ${words[-2]} == '2>&' ) ]]; then
    key='2>&1'                                   # zsh splits 2>&1 into "2>&" "1"
  elif (( ${+_GHOST_SYMBOLS[$last]} )); then
    key=$last
  elif [[ $1 != *[[:space:]] && $last == *'*'* && $last != *[\'\"\\]* ]]; then
    key='*'                                      # an unquoted * in the word being typed
  fi
  [[ -n $key ]] || return 1
  print -r -- ${_GHOST_SYMBOLS[$key]}
}

# ---------------------------------------------------------------------------
# THE BACKEND — runs in a background subshell for every change to the line.
# It receives the current buffer on stdin and prints one line,
# "full command<TAB>description", where the command begins with that buffer.
# Printing nothing means no suggestion. Sources are tried in order; the first
# one with an answer wins.
# ---------------------------------------------------------------------------
typeset -g AWA_COMPLETE_HISTORY=${AWA_COMPLETE_HISTORY:-5}   # look behind x commands
_ghost_backend() {
  local buf
  IFS= read -r buf

  _ghost_from_man "$buf" && return # flag suggestions parsed from the man page

  # A tip for a symbol just typed (|, &&, >, *, ...), shown above whatever
  # else is described, or on its own.
  local tip
  tip=$(_ghost_symbol_tip "$buf")

  # Past commands from the SQLite history (awa-history.plugin.zsh, if loaded),
  # described by what their flags do.
  local hit flags
  if (( $+functions[_awa_history_suggest] )) && hit=$(_awa_history_suggest "$buf"); then
    hit=${hit%%$'\t'*}
    flags=$(_ghost_explain_flags "$buf" "$hit")
    print -r -- "$hit"$'\t'"${tip}${tip:+${flags:+$GHOST_DESC_SEP}}${flags}"
    return
  fi

  # Only a symbol tip: describe it, with no gray text (like a complete flag).
  if [[ -n $tip ]]; then
    print -r -- "$buf"$'\t'"$tip"
    return
  fi

  # Nothing to suggest, but the last word is a complete flag (`mkdir -p`,
  # `tar -czf`): still say what it does. The "suggestion" is the line itself,
  # which _ghost_show draws as a description with no gray text.
  local -a words=(${(z)buf})
  local last=${words[-1]} desc
  if [[ $buf != *[[:space:]] && $last == -?* ]] &&
     desc=$(_ghost_explain_flags "${buf%"$last"}" "$buf"); then
    print -r -- "$buf"$'\t'"$desc"
    return
  fi

  # Last: ask the model to finish the line, from your last 5 commands.
  # Wait for a 0.5 s pause first (SRS).
  (( $+commands[awa-client] )) || return
  sleep 0.5
  local guess
  guess=$(fc -ln -$AWA_COMPLETE_HISTORY 2>/dev/null | awa-client complete "$buf" 2>/dev/null)
  local -a gw=(${(z)guess})
  [[ $guess == "$buf"?* ]] || return                  # must add something
  whence -- "${gw[1]}" >/dev/null || return           # first word must be a real command
  (( $+functions[_awa_is_destructive] )) && _awa_is_destructive "$guess" && return   # never suggest rm -rf
  print -r -- "$guess"$'\t'"guessed by the model"
}

# --- draw / clear ----------------------------------------------------------
_ghost_show() {
  local suggestion=$1 desc=$2
  # Description only: the line is already complete (e.g. `mkdir -p`, a whole
  # flag with nothing longer to complete to), but there's something to say
  # about it. No gray text, and nothing for Right arrow to accept.
  if [[ -n $desc && $suggestion == "$BUFFER" ]]; then
    POSTDISPLAY=""
    region_highlight=("${(@)region_highlight:#*memo=ghost*}")
    GHOST_SUGGESTION="" GHOST_DESC=$desc
    local -a lines=("# "${^${(@ps:$GHOST_DESC_SEP:)GHOST_DESC}})
    zle -M "${(pj:\n:)lines}"
    return
  fi
  if [[ -z $suggestion || $suggestion != "$BUFFER"* || $suggestion == "$BUFFER" ]]; then
    # clear the description line, whether it came with a suggestion or alone
    [[ -n $GHOST_SUGGESTION || -n $GHOST_DESC ]] && zle -M ""
    POSTDISPLAY=""
    region_highlight=("${(@)region_highlight:#*memo=ghost*}")
    GHOST_SUGGESTION="" GHOST_DESC=""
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
  # zle -M does draw real newlines, so each part of the description (e.g.
  # each flag) gets its own "# " line.
  [[ $# -ge 2 ]] && GHOST_DESC=$desc           # no 2nd arg: keep the old one
  local -a lines=("# "${^${(@ps:$GHOST_DESC_SEP:)GHOST_DESC}})   # "# " before each
  zle -M "${GHOST_DESC:+${(pj:\n:)lines}}"
}

# --- cancel any in-flight worker -------------------------------------------
_ghost_cancel() {
  if [[ -n $GHOST_FD ]]; then
    zle -F "$GHOST_FD" 2>/dev/null             # remove the fd handler
    # Close our read end. The braces matter: `exec ... 2>/dev/null` would send
    # the whole shell's error messages to /dev/null from then on.
    { exec {GHOST_FD}<&- } 2>/dev/null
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
  [[ -z $BUFFER ]] && GHOST_OFF_FOR_LINE=0      # line cleared: suggestions back on
  (( GHOST_OFF_FOR_LINE )) && return            # dismissed with Left arrow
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
# Right arrow accepts. Bound to both the plain sequence and whatever
# terminfo says Right actually sends: many systems (e.g. Debian/Ubuntu's
# /etc/zsh/zshrc) switch the terminal into "application cursor key" mode
# while zle is active, which changes Right from ^[[C to ^[OC on most
# terminals. Binding only one leaves the other doing plain cursor movement.
zmodload zsh/terminfo 2>/dev/null
bindkey '^[[C' _ghost_accept
[[ -n ${terminfo[kcuf1]} ]] && bindkey "${terminfo[kcuf1]}" _ghost_accept

# --- dismiss the suggestion ------------------------------------------------
# Left arrow: if a suggestion is showing and the cursor is at the end, hide it
# and stop suggesting until this command is run or the line is cleared.
# Otherwise behave like a normal Left arrow.
typeset -g GHOST_OFF_FOR_LINE=0
_ghost_dismiss() {
  if [[ -z $GHOST_SUGGESTION ]] || (( CURSOR < $#BUFFER )); then
    zle backward-char
    return
  fi
  _ghost_cancel
  _ghost_show ""
  GHOST_OFF_FOR_LINE=1
}
zle -N _ghost_dismiss
# Bound twice for the same reason as Right arrow above.
bindkey '^[[D' _ghost_dismiss
[[ -n ${terminfo[kcub1]} ]] && bindkey "${terminfo[kcub1]}" _ghost_dismiss

# Clear ghost state when a line is accepted.
_ghost_reset() {
  _ghost_cancel
  # No `zle -M ""` here: zsh erases the description itself when the line ends,
  # and a message set this late makes it skip drawing the next prompt.
  POSTDISPLAY=""; GHOST_SUGGESTION=""; GHOST_DESC=""; GHOST_BUFFER=""; GHOST_OFF_FOR_LINE=0
  zle -R                     # redraw once more, so the gray text doesn't stay on the old line
}
add-zle-hook-widget line-finish _ghost_reset

print -r -- "async-ghost: loaded."