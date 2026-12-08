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
  reply=("${(@)words[1,-2]}")                   # the command's words before the looked-up one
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

  local flag desc f alt
  local -a seg=("${reply[@]}") lines=("${(@f)$(<$REPLY)}")
  # Options already on the line (ls -a --a must not offer --all, the same
  # option as -a): a word the man page lists as an option counts whole
  # (find -type, --all), anything else is a bundle (-la -> -l -a).
  local -A documented have
  for flag in ${lines%%$'\t'*}; do
    _ghost_flag_forms "$flag"; for f in $reply; do documented[$f]=1; done
  done
  for f in ${seg[2,-1]}; do
    [[ $f == -?* ]] || continue
    f=${f%%=*}
    if [[ -n ${documented[$f]} || $f == --* ]]; then have[$f]=1
    else for alt in ${(s::)${f#-}}; do have[-$alt]=1; done
    fi
  done

  local -i skip
  local line
  for line in "${lines[@]}"; do
    flag=${line%%$'\t'*} desc=${line#*$'\t'}
    _ghost_flag_forms "$flag"
    skip=0
    for alt in $reply; do [[ -n ${have[$alt]} ]] && skip=1; done
    (( skip )) && continue                         # this option is already there
    for f in $reply; do
      if [[ $f == "$last"* && $f != "$last" ]]; then
        # The description names every form of the option, so learners see the
        # short and long spellings together: "-a, --all: do not ignore ...".
        print -r -- "${buf%$last}$f"$'\t'"${(j:, :)reply}: ${(j: :)${=${desc%%.  *}}}"
        return 0
      fi
    done
  done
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

  # Flags already typed aren't explained again, even inside a bundle: for
  # `tar -cz` -> `tar -czf ...` only -f is new. (Whole if the man page knows
  # the word, otherwise a bundle of letters; every spelling counts.)
  local -A typed
  local w
  for w in $bw; do
    [[ $w == -?* ]] || continue
    w=${w%%=*}
    if [[ -n ${known[$w]} || $w == --* ]]; then typed[$w]=1
    else for f in ${(s::)${w#-}}; do typed[-$f]=1; done
    fi
  done

  local -a out=() look
  local c alt
  local -i skip
  for f in $flags; do
    if [[ -n ${known[$f]} ]]; then look=($f)
    elif [[ $f == -[^-]?* ]]; then look=(); for c in ${(s::)${f#-}}; do look+=(-$c); done
    else continue
    fi
    for c in $look; do
      desc=${known[$c]}
      [[ -n $desc ]] || continue
      skip=0
      for alt in ${(s:, :)forms[$c]}; do [[ -n ${typed[$alt]} ]] && skip=1; done
      (( skip )) || out+=("${forms[$c]}: $desc")          # "-a, --all: ..."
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

# Does option $2 take a value, according to man page cache file $1? Its
# column shows one: "-f, --file=ARCHIVE", "-m <msg>", "-type c".
_ghost_flag_takes_value() {
  local col rest
  while IFS=$'\t' read -r col rest; do
    _ghost_flag_forms "$col"
    if (( ${reply[(Ie)$2]} )); then
      [[ $col == *[=\<]* || $col == *[[:alnum:]]' '[^-]* ]]
      return
    fi
  done < $1
  return 1
}

# --- flag hints --------------------------------------------------------------
# Teach flags you don't know yet: after `ls ` (or `ls -l `, until an argument
# is typed) show a few useful flags you haven't used, one "# try" line each.
# "Useful" = how often people use them with that command, counted from NL2Bash
# (data/flag-hints.tsv, built by data/build_flag_hints.py). Flags you've used
# 3+ times yourself are skipped, and only flags the man page documents are shown.
typeset -g GHOST_FLAG_HINTS=${GHOST_FLAG_HINTS:-1}        # 0 = no hints
typeset -g GHOST_FLAG_HINTS_COUNT=${GHOST_FLAG_HINTS_COUNT:-3}
typeset -g _GHOST_HINTS_FILE="${${(%):-%x}:A:h}/data/flag-hints.tsv"
typeset -g _GHOST_PAIRS_FILE="${${(%):-%x}:A:h}/data/flag-pairs.tsv"
# Say so once if the hint data is missing (e.g. a copy without the data
# folder), instead of hints silently never appearing.
if (( GHOST_FLAG_HINTS )) && [[ ! -s $_GHOST_HINTS_FILE ]]; then
  print -u2 -r -- "async-ghost: flag hints are off: ${_GHOST_HINTS_FILE} is missing (rebuild it with data/build_flag_hints.py)"
fi

# The rows of table $1 (flag-hints.tsv or flag-pairs.tsv) for this command,
# into reply: those for the man page's name first (git-commit, from tldr),
# else for the program (git). awk picks them out, so the large tables are
# never read line by line in zsh.
_ghost_table_rows() {
  local file=$1 page=$2 cmd=$3
  reply=()
  [[ -r $file ]] || return 1
  reply=("${(@f)$(awk -F'\t' -v k="$page" '$1 == k' $file)}")
  [[ -z ${reply[1]} && $cmd != $page ]] &&
    reply=("${(@f)$(awk -F'\t' -v k="$cmd" '$1 == k' $file)}")
  [[ -n ${reply[1]} ]] || { reply=(); return 1 }
}

# Hints for line $1, in $reply: (flag "description line") pairs, best first.
# Returns 1 when it isn't a moment for hints.
_ghost_flag_hints() {
  (( GHOST_FLAG_HINTS )) || return 1
  local buf=$1 REPLY
  local -a words=(${(z)buf})
  # Right after the command or one of its flags ("ls ", "ls -l "), or on a
  # lone "-", which asks for a flag even after arguments ("ls -l /tmp -").
  local -i dash=0
  if [[ ${words[-1]} == - && $buf != *[[:space:]] ]]; then
    words[-1]=() dash=1                            # "ls -": hints for ls
  elif [[ $buf != *[[:space:]] ]]; then
    return 1
  fi
  _ghost_man_page "${words[@]}" - || return 1
  local page=$REPLY w f
  local -a seg=("${reply[@]}")
  for w in ${seg[2,-1]}; do
    (( dash )) && break                            # asked for a flag: arguments don't matter
    [[ $w == -* ]] && continue
    [[ $page == *-$w ]] && continue                # a subcommand (git commit)
    [[ $page == find ]] && continue                # find: paths, then options and their values
    return 1                                       # an argument was typed: done
  done
  _ghost_flags_file $page || return 1
  local cache=$REPLY

  # After an option that needs a value (tar -czf , head -n ), the value comes
  # next, not another flag.
  w=${seg[-1]}
  if (( ! dash )) && [[ $w == -?* && $w != *=* ]]; then
    if [[ $w == --* ]] || grep -q -- "^${w}[ ,=<	]" $cache 2>/dev/null; then f=$w
    else f=-${w[-1]}
    fi
    _ghost_flag_takes_value $cache $f && return 1
  fi
  REPLY=$cache

  # Every documented flag: its forms and description, from the man cache.
  local -A desc forms
  local flag d
  while IFS=$'\t' read -r flag d; do
    _ghost_flag_forms "$flag"
    for f in $reply; do
      [[ -n ${desc[$f]} ]] && continue
      desc[$f]=${(j: :)${=${d%%.  *}}}
      forms[$f]=${(j:, :)reply}
    done
  done < $REPLY

  # Flags already on the line: whole if the man page knows the word (find's
  # -type, --all), otherwise a bundle to split (-la -> -l -a).
  local -A have
  for w in ${seg[2,-1]}; do
    [[ $w == -?* ]] || continue
    w=${w%%=*}
    if [[ -n ${desc[$w]} || $w == --* ]]; then have[$w]=1
    else for f in ${(s::)${w#-}}; do have[-$f]=1; done
    fi
  done

  # Flags you already use a lot with this command: no need to teach them.
  local -A known
  local cmd=${seg[1]}
  if (( $+functions[_awa_sql] )) && [[ -s $AWA_DB ]] && _ghost_plain_name $cmd; then
    local -A seen
    local c
    for c in "${(@f)$(_awa_sql "SELECT command FROM commands WHERE command LIKE '$cmd %' LIMIT 300;")}"; do
      for w in ${(z)c}; do
        if [[ $w == --* ]]; then (( seen[${w%%=*}]++ ))
        elif [[ $w == -[[:alpha:]]* ]]; then for f in ${(s::)${w#-}}; do (( seen[-$f]++ )); done
        fi
      done
    done
    for f in ${(k)seen}; do (( seen[$f] >= 3 )) && known[$f]=1; done
  fi

  # Candidates. First, flags that go with the ones already typed (tar -c ->
  # -f, -v, -z), scored by how many commands used both: added up over every
  # typed flag (and each of its spellings), so flags that go with several
  # typed ones rise. Counts rather than percentages, so a rare spelling
  # (--create, seen a dozen times) can't outrank the common partners of -c.
  # Only partners seen in at least 5% of a flag's uses.
  local -a order=()
  if (( $#have )) && _ghost_table_rows $_GHOST_PAIRS_FILE $page $cmd; then
    local -a prows=("${reply[@]}")
    local -A typed score
    for w in ${(k)have}; do                        # each typed flag, in all its spellings
      typed[$w]=1
      for alt in ${(s:, :)forms[$w]}; do typed[$alt]=1; done
    done
    local row pc pa pb both total src
    for row in $prows; do
      IFS=$'\t' read -r pc pa pb both total src <<<"$row"
      [[ -n ${typed[$pa]} ]] || continue
      (( total > 0 && both * 1000 / total >= 50 )) || continue
      (( score[$pb] += both ))
    done
    local -a ranked=()
    for f in ${(k)score}; do ranked+=("${(l:6::0:)score[$f]}:$f"); done
    order=(${${(On)ranked}#*:})                    # highest score first
  fi
  # Then the popular ones for this command, in order.
  if _ghost_table_rows $_GHOST_HINTS_FILE $page $cmd; then
    local hrow
    for hrow in $reply; do
      hrow=${hrow#*$'\t'}; order+=(${hrow%%$'\t'*})     # the flag column
    done
  fi
  # A lone "-" with no usage data: fall back to the man page's order.
  if (( ! $#order )) && [[ ${${(z)buf}[-1]} == - ]]; then
    while IFS=$'\t' read -r flag d; do
      _ghost_flag_forms "$flag"; order+=(${reply[1]})
    done < $REPLY
  fi

  reply=()
  local -A done_forms
  local alt
  local -i skip
  for f in $order; do
    [[ -n ${desc[$f]} ]] || continue               # undocumented: skip (also filters noise)
    [[ -n ${done_forms[${forms[$f]}]} ]] && continue
    skip=0
    for alt in ${(s:, :)forms[$f]}; do             # -a and --all are the same flag
      [[ -n ${have[$alt]} || -n ${known[$alt]} ]] && skip=1
    done
    (( skip )) && continue
    done_forms[${forms[$f]}]=1
    reply+=($f "try ${forms[$f]}: ${desc[$f]}")
    (( $#reply >= 2 * GHOST_FLAG_HINTS_COUNT )) && break
  done
  (( $#reply ))
}

# While typing a bundle of short flags (tar -cz, ls -la), suggest the flag
# that most often goes with the ones typed (f), as one more letter: never a
# flag that's already there, and nothing after a flag that takes a value
# (tar -czf: a file name comes next). In REPLY: "line<TAB>description".
_ghost_bundle_next() {
  local buf=$1                                   # (not local REPLY: the answer goes there)
  local -a words=(${(z)buf})
  local last=${words[-1]}
  [[ $buf != *[[:space:]] && $last == -[[:alpha:]]* && ${last#-} != *[^[:alpha:]]* ]] || return 1
  # Two letters or more: you're combining flags. With just one (mkdir -p),
  # explaining that flag is more useful, so leave it to the description.
  (( $#last >= 3 )) || return 1
  _ghost_man_page "${words[@]}" || return 1
  _ghost_flags_file $REPLY || return 1
  _ghost_flag_takes_value $REPLY -${last[-1]} && return 1
  _ghost_flag_hints "$buf " || return 1          # ranked: flags used together first
  local flag d
  for flag d in "${reply[@]}"; do
    [[ $flag == -[[:alpha:]] ]] || continue       # a one-letter flag joins the bundle
    # Never suggest a dangerous command (rm -r -> rm -rf): try the next flag.
    (( $+functions[_awa_is_destructive] )) && _awa_is_destructive "$buf${flag#-}" && continue
    REPLY="$buf${flag#-}"$'\t'"${d#try }"
    return 0
  done
  return 1
}

# ---------------------------------------------------------------------------
# THE BACKEND — runs in a background subshell for every change to the line.
# It receives the current buffer on stdin and prints one line,
# "full command<TAB>description", where the command begins with that buffer.
# Printing nothing means no suggestion. Sources are tried in order; the first
# one with an answer wins.
# ---------------------------------------------------------------------------
# Model suggestions: the last source, used when nothing else has an answer.
typeset -g AWA_MODEL_COMPLETE=${AWA_MODEL_COMPLETE:-1}       # 0 = never ask the model
typeset -g AWA_COMPLETE_HISTORY=${AWA_COMPLETE_HISTORY:-5}   # look behind x commands
typeset -g AWA_COMPLETE_MINLEN=${AWA_COMPLETE_MINLEN:-2}     # don't ask about less than this
typeset -g AWA_COMPLETE_PAUSE=${AWA_COMPLETE_PAUSE:-0.5}     # wait this long after typing stops

# Ask awa-client to finish line $1, using your last commands as context; the
# answer goes in REPLY. If you type again meanwhile, the backend is signalled;
# the trap then also stops awa-client, so an abandoned question doesn't keep
# the model busy. (Sets REPLY rather than printing: called as $(...) it would
# run in yet another process, which the signal never reaches.)
_ghost_model_complete() {
  local fd pid
  REPLY=""
  exec {fd}< <(fc -ln -$AWA_COMPLETE_HISTORY 2>/dev/null | awa-client complete "$1" 2>/dev/null)
  pid=${sysparams[procsubstpid]:-}
  [[ -n $pid ]] && trap "pkill -TERM -P $pid 2>/dev/null; kill -TERM $pid 2>/dev/null; exit" TERM HUP
  IFS= read -r -u $fd REPLY
  { exec {fd}<&- } 2>/dev/null
}

# Is the model's guess $2 for typed line $1 worth showing? It must add to what
# was typed, start with a real command, not be dangerous, and not make things
# up: a word it adds can't be a URL, user@host or IP address, and a path it
# adds must exist (SDD O4: never suggest files that don't exist).
_ghost_model_ok() {
  local buf=$1 guess=$2 w p
  [[ $guess == "$buf"?* && $guess != *$'\n'* && $#guess -le 300 ]] || return 1
  local -a gw=(${(z)guess}) bw=(${(z)buf})
  whence -- "${(Q)gw[1]}" >/dev/null || return 1
  (( $+functions[_awa_is_destructive] )) && _awa_is_destructive "$guess" && return 1
  # Words the model added (the last typed word may have been extended).
  local -i from=$#bw
  [[ $buf == *[[:space:]] ]] && (( from++ ))
  for w in ${gw[from,-1]}; do
    # Only plain words: no pipes, ;, &&, redirects, $(...) or `...` added by
    # the model. Those can do far more than what was typed: a guessed
    # `kill -9 $(ps ... | awk ...)` kills unrelated processes, and a guessed
    # `> file` overwrites a file.
    [[ $w == ('|'|'||'|'&&'|';'|'&'|'|&'|'>'|'>>'|'<'|'<<'|'<<<'|'2>'|'2>&'|'&>'|'>|') ]] && return 1
    [[ $w == *'$('* || $w == *'`'* || $w == *'<('* || $w == *'>('* ]] && return 1
    p=${(Q)w}
    [[ $p == *://* || $p == [^-]*@*.* ]] && return 1                        # URL, user@host
    [[ $p == <->.<->.<->.<->* ]] && return 1                                # IP address
    if [[ $p == */* && $p != -* && $p != *[\*\?\[]* ]]; then                 # a path (not a glob)
      [[ -e ${~p} ]] 2>/dev/null || return 1
    fi
  done
  return 0
}
_ghost_backend() {
  local buf
  IFS= read -r buf

  # "ls -": suggest the most useful flag (not the man page's first one),
  # with the other hints listed under it.
  local -a hints
  if [[ $buf == *[[:space:]]- ]] && _ghost_flag_hints "$buf"; then
    hints=("${reply[@]}")
    print -r -- "${buf%-}${hints[1]}"$'\t'"${(pj:$GHOST_DESC_SEP:)${(@)hints[2,-1]:#-*}}"
    return
  fi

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

  # Typing a bundle of short flags: suggest the next one that usually goes
  # with them (tar -cz -> tar -czf), described on its own.
  if _ghost_bundle_next "$buf"; then
    print -r -- "$REPLY"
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

  # Right after a command (or its flags), with nothing else to suggest:
  # teach a few flags you haven't used yet.
  if _ghost_flag_hints "$buf"; then
    hints=("${reply[@]}")
    print -r -- "$buf"$'\t'"${(pj:$GHOST_DESC_SEP:)${(@)hints:#-*}}"
    return
  fi

  # Last: ask the model to finish the line, from your last few commands.
  # Only after a pause in typing (SRS): typing again kills this lookup during
  # the sleep, so the model is never asked about half-typed words.
  (( AWA_MODEL_COMPLETE && $+commands[awa-client] )) || return
  (( ${#${buf//[[:space:]]/}} >= AWA_COMPLETE_MINLEN )) || return
  sleep $AWA_COMPLETE_PAUSE
  local guess REPLY
  _ghost_model_complete "$buf"; guess=$REPLY
  _ghost_model_ok "$buf" "$guess" || return
  print -r -- "$guess"$'\t'"$(_ghost_explain_flags "$buf" "$guess")"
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
  # The line goes in with <<< rather than `print | _ghost_backend`: a pipe
  # would run the backend in a child process, so cancelling (which signals
  # GHOST_PID) wouldn't reach it, or the awa-client it may be waiting on.
  exec {readfd}< <(_ghost_backend <<<"$BUFFER")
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