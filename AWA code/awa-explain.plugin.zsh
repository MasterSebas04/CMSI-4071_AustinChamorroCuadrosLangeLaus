# awa-explain.plugin.zsh: AWA's Terminal Translate Subsystem (TTS).
# Explains the command you've typed, in plain English, under the prompt.
#
#   source "/path/to/AWA code/awa-history.plugin.zsh"   # first: the saved-answer database
#   source "/path/to/AWA code/awa-explain.plugin.zsh"
#   source "/path/to/AWA code/async-ghost.plugin.zsh"   # optional: TAS ghost text
#
# Use:
#   type a command, press Esc then e (or Alt+E)    explanation appears under the prompt
#   awa-explain 'tar -czf backup.tar.gz src/'      same thing, as a command
#
# Where an answer comes from, fastest first (SRS 2.2.1.2):
#   rule   the table below, for simple commands
#   saved  explained before, read from the SQLite database
#   model  the fine-tuned model, through Ollama
#
# Settings: AWA_MODEL = which Ollama model to ask (default awa-explain)

# Dowload zsh model to tell the time
zmodload zsh/datetime 2>/dev/null          # $EPOCHREALTIME, for timing answers

typeset -g AWA_MODEL="${AWA_MODEL:-awa-explain}"
typeset -g AWA_OLLAMA_URL="${AWA_OLLAMA_URL:-http://127.0.0.1:11434}"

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
typeset -ga AWA_DANGER_PATTERNS=(
  '*rm -rf*' '*rm -fr*' '*rm -Rf*' '*rm -r *'
  '*dd if=*' '*mkfs*' '*> /dev/sd*'
  '*chmod -R 777*'
  '*git reset --hard*' '*git push --force*' '*git push -f*'
  '*shutdown*' '*reboot*'
  '*-delete*' '*:\(\)*' '*shred *' '*wipefs*' '*kill -9 -1*'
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

  # 3. model: ask the fine-tuned model through Ollama's API.
  #    raw: send the prompt exactly as written, with no template.
  #    The prompt MUST match the training format in build_dataset.py.
  (( $+commands[curl] && $+commands[jq] )) || { print -r -- "error"$'\t'"needs curl and jq"; return 1; }
  local body
  body=$(jq -n --arg model "$AWA_MODEL" --arg prompt "Bash: $cmd"$'\n'"English:" \
    '{model: $model, prompt: $prompt, raw: true, stream: false,
      options: {temperature: 0, num_predict: 80, stop: ["\n"]}}')
  answer=$(curl -s --max-time 30 "$AWA_OLLAMA_URL/api/generate" -d "$body" | jq -r '.response // empty')
  answer=${answer%%$'\n'*}                  # first line only
  answer=${answer# }                       # the model starts its answer with a space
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
  print -r -- "model"$'\t'"$answer"
}

# --- layer 2: the key (Esc e) ----------------------------------------------------------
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
bindkey '^Xe' _awa_explain_widget                         # Esc then e, or Alt+E

# --- layer 3: the command (awa-explain '...') -------------------------------------------
awa-explain() {
  [[ -n $1 ]] || { print -u2 "usage: awa-explain '<command>'"; return 1; }
  local t0=$EPOCHREALTIME result
  result=$(_awa_explain_text "$*")
  local from=${result%%$'\t'*} answer=${result#*$'\t'}
  _awa_is_destructive "$*" && print -P "%F{red}!! DESTRUCTIVE !!%f"
  printf '%s   [%s %.1fs]\n' "$answer" "$from" $(( EPOCHREALTIME - t0 ))
}