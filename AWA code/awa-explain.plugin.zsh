# awa-explain.plugin.zsh: AWA's Terminal Translate Subsystem (TTS).
# Explains the command you've typed, in plain English, under the prompt.
#
#   source "/path/to/AWA code/awa-history.plugin.zsh"   # first: the saved-answer database
#   source "/path/to/AWA code/awa-explain.plugin.zsh"
#   source "/path/to/AWA code/async-ghost.plugin.zsh"   # optional: TAS ghost text
#
# Use:
#   type a command, press Ctrl-X then e            explanation appears under the prompt
#   awa-explain 'tar -czf backup.tar.gz src/'      same thing, as a command
#   awa-explanations [n]                           show your last n saved explanations (default 10)
#
# Where an answer comes from, fastest first (SRS 2.2.1.2):
#   rule   the table below, for simple commands
#   saved  explained before, read from the SQLite database
#   model  the fine-tuned model, through Ollama
#
# Settings: AWA_MODEL = which Ollama model to ask (default awa-explain)

# Dowload zsh model to tell the time
zmodload zsh/datetime 2>/dev/null          # $EPOCHREALTIME, for timing answers

typeset -gx AWA_MODEL="${AWA_MODEL:-awa-explain}"
typeset -gx AWA_OLLAMA_URL="${AWA_OLLAMA_URL:-http://127.0.0.1:11434}"

# Clear saved explanations when the model changes, so stale answers from a
# different model don't keep showing up as "saved". (A model column on the
# explanations table would avoid clearing at all, but that's more work.)
_awa_explain_check_model() {
  (( $+functions[_awa_sql] )) || return
  local last=$(_awa_sql "SELECT value FROM settings WHERE key = 'last_model';")
  [[ -n $last && $last != $AWA_MODEL ]] && _awa_sql "DELETE FROM explanations;"
  _awa_sql "INSERT OR REPLACE INTO settings (key, value) VALUES ('last_model', $(_awa_sql_quote "$AWA_MODEL"));"
}
_awa_explain_check_model

# --- simple commands (SRS 2.2.5: deterministic hashmap) ------------------------
# Pairs: an exact command, then its explanation. Add more freely.
typeset -gA AWA_SIMPLE=(
  'pwd'         'print the full path of the directory you are in'
  'ls'          'list the files in this directory'
  'ls -la'      'list every file here, including hidden ones, with details'
  'cd'          'go to your home directory'
  'cd ..'       'go up one directory'
  'clear'       'clear the terminal screen'
  'whoami'      'print your username'
  'date'        'print the current date and time'
  'git status'  'show which files changed since the last commit'
  'git log'     'show the history of commits'
)

# --- danger rules (SRS 2.2.1.3.1) ------------------------------------------------
# Warnings are rules here, not something the model learns. * matches anything.
# Write them the way _awa_is_destructive tidies a command: it turns ":(){" into ": () {".
typeset -ga AWA_DANGER_PATTERNS=(
  '*rm -rf*' '*rm -fr*' '*rm -Rf*' '*rm -r *'
  '*dd if=*' '*mkfs*' '*> /dev/sd*'
  '*chmod -R 777*'
  '*git reset --hard*' '*git push* --force*' '*git push* -f*'     # the flag can come after the branch
  '*shutdown*' '*reboot*'
  '*-delete*' '*: \(\)*' '*shred *' '*wipefs*' '*kill -9 -1*'
)

_awa_is_destructive() {
  local cmd=${(j: :)${(z)1}} pattern      # tidy spaces: "rm  -rf" -> "rm -rf"
  for pattern in $AWA_DANGER_PATTERNS; do
    [[ $cmd == ${~pattern} ]] && return 0
  done
  return 1
}

# --- layer 1: get an explanation -------------------------------------------------
# Prints "source<TAB>explanation", the same tab format as async-ghost's backend.
# Anything that wants an explanation calls this: the key, the command, ghost text later.
_awa_explain_text() {
  local cmd=${(j: :)${(z)1}} answer        # tidy spaces: "ls   -la" -> "ls -la"

  # 1. rule: a simple command we know by heart
  answer=${AWA_SIMPLE[$cmd]}
  [[ -n $answer ]] && { print -r -- "rule"$'\t'"$answer"; return 0; }

  # 2. saved: explained before (explanations table, from awa-history)
  if (( $+functions[_awa_sql] )); then
    answer=$(_awa_sql "SELECT explanation FROM explanations WHERE command = $(_awa_sql_quote "$cmd");")
    [[ -n $answer ]] && { print -r -- "saved"$'\t'"$answer"; return 0; }
  fi

  # 3. model: ask the fine-tuned model through the Rust client (SDD Client).
  #    The prompt format lives in awa-client/src/main.rs.
  (( $+commands[awa-client] )) || { print -r -- "error"$'\t'"awa-client is not installed"; return 1; }
  answer=$(awa-client explain "$cmd" 2>/dev/null)
  if [[ -z $answer ]]; then
    print -r -- "error"$'\t'"no answer: is Ollama running, with the $AWA_MODEL model?"
    return 1
  fi

  # Save it, so next time is instant.
  # View the saved answers with: sqlite3 ~/.awa/explanations.db 'SELECT * FROM explanations;'
  if (( $+functions[_awa_sql] )); then
    local danger=0
    _awa_is_destructive "$cmd" && danger=1
    _awa_sql "INSERT OR REPLACE INTO explanations (command, explanation, destructive)
              VALUES ($(_awa_sql_quote "$cmd"), $(_awa_sql_quote "$answer"), $danger);"
  fi
  print -r -- "model $AWA_MODEL"$'\t'"$answer"
}

# --- layer 2: the key (Ctrl-X e) -------------------------------------------------------
_awa_explain_widget() {
  [[ -z ${BUFFER//[[:space:]]/} ]] && return              # nothing typed

  # If TAS ghost text is showing, explain the full suggestion and put the
  # suggested part in {} (SRS 3.2.2.2).
  local cmd=$BUFFER header=""
  if [[ -n $GHOST_SUGGESTION && $GHOST_SUGGESTION == "$BUFFER"* ]]; then
    cmd=$GHOST_SUGGESTION
    header="$BUFFER{${GHOST_SUGGESTION#$BUFFER}}"$'\n'
  fi

  zle -R "AWA: explaining..."                             # show this right away
  local t0=$EPOCHREALTIME result
  result=$(_awa_explain_text "$cmd")
  local from=${result%%$'\t'*} answer=${result#*$'\t'} took
  printf -v took '%.1fs' $(( EPOCHREALTIME - t0 ))

  if [[ $from == error ]]; then
    zle -M "AWA: $answer"
    return
  fi
  local warning=""
  _awa_is_destructive "$cmd" && warning="!! DESTRUCTIVE !! "   # SRS 2.2.3.2
  zle -M "${header}${warning}# $answer   [$from $took]"
}
zle -N _awa_explain_widget                                # register the widget with zle
bindkey '^Xe' _awa_explain_widget                         # Ctrl-X then e

# --- layer 3: the command (awa-explain '...') -------------------------------------------
awa-explain() {
  [[ -n $1 ]] || { print -u2 "usage: awa-explain '<command>'"; return 1; }
  local t0=$EPOCHREALTIME result
  result=$(_awa_explain_text "$*")
  local from=${result%%$'\t'*} answer=${result#*$'\t'}
  _awa_is_destructive "$*" && print -P "%F{red}!! DESTRUCTIVE !!%f"
  printf '%s   [%s %.1fs]\n' "$answer" "$from" $(( EPOCHREALTIME - t0 ))
}

# awa-explanations [n]   show your last n saved explanations (default 10)
awa-explanations() {
  local n=${1:-10}
  [[ $n == <-> ]] || { print -u2 "usage: awa-explanations [count]"; return 1; }
  (( $+functions[_awa_sql] )) || { print -u2 "awa-explanations: history isn't loaded"; return 1; }
  _awa_sql -column -header "
    SELECT datetime(created_at, 'unixepoch', 'localtime') AS saved_at,
           destructive AS danger, command, explanation
    FROM explanations ORDER BY created_at DESC LIMIT $n;"
}

# --- layer 4: ask before a dangerous command runs (SRS 2.2.3.2) -------------------
# Enter on a destructive command shows what it does and waits for y.
# Any other key keeps the command on the line, so you can fix it.
_awa_confirm_enter() {
  if ! _awa_is_destructive "$BUFFER"; then
    zle _awa_orig_accept_line              # safe: run it as usual
    return
  fi

  zle -R "AWA: explaining..."
  local result=$(_awa_explain_text "$BUFFER")
  local answer=${result#*$'\t'}            # drop the "source<TAB>" part

  zle -M "!! DESTRUCTIVE !! # $answer"$'\n'"Run it? [y/N]"   # -M shows real line breaks
  zle -R                                                     # draw it now, before waiting for a key  local key
  read -k 1 key                            # wait for one key

  if [[ $key == [yY] ]]; then
    zle _awa_orig_accept_line              # yes: run it
  else
    zle -M "AWA: not run"                  # no: leave it on the line
  fi
}

# Take over Enter once per shell, and call whatever Enter did before us,
# so other plugins that wrap Enter (like keycatch) keep working.
if (( ! ${+_AWA_CONFIRM_WRAPPED} )); then
  typeset -g _AWA_CONFIRM_WRAPPED=1
  zle -A accept-line _awa_orig_accept_line
  zle -N accept-line _awa_confirm_enter
fi