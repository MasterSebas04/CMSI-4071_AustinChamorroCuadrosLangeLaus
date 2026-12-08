# awa-diagnostics.plugin.zsh
# Shows AWA's total impact on this computer: CPU, memory, GPU and storage,
# while idle and while the model is answering.
#
#   source "/path/to/AWA code/awa-history.plugin.zsh"      # first
#   source "/path/to/AWA code/awa-diagnostics.plugin.zsh"
#
#   awa-diagnostics          takes a few seconds; saves nothing
#
# How it measures: it adds up AWA's own processes (the Ollama server, the model
# process the server starts, and awa-client), not the whole system. So other
# running programs don't count, and no "before AWA" baseline is needed.
# GPU use is the exception: it can only be read for the whole GPU.

zmodload zsh/datetime 2>/dev/null          # $EPOCHREALTIME

# The fixed set of tasks for the "answering" numbers, short to long. They go
# straight to awa-client, so built-in and saved answers are never used.
typeset -ga AWA_DIAG_TASKS=(
  'du -sh * | sort -h'
  'tar -czf backup.tar.gz src/'
  'grep -rn "TODO" --include="*.py" .'
  'find . -name "*.log" -mtime +7 -exec gzip {} \;'
  "ps aux | awk '{print \$4, \$11}' | sort -rn | head -5"
)

# --- small helpers ---------------------------------------------------------------
# _awa_diag_size BYTES [BASE]  ->  "1.6 GB". BASE is 1000 for disk (the default)
# and 1024 for memory, which is how macOS and most system monitors count.
_awa_diag_size() {
  local -F n=$1 base=${2:-1000}
  if   (( n >= base ** 3 )); then printf '%.1f GB' $(( n / base ** 3 ))
  elif (( n >= base ** 2 )); then printf '%.0f MB' $(( n / base ** 2 ))
  else                            printf '%.0f KB' $(( n / base ))
  fi
}

# CPU time as ps prints it, in seconds: 1:02.50 (macOS), 00:01:02 or 1-00:00:00 (Linux)
_awa_diag_seconds() {
  local t=$1 part
  local -F total=0 days=0
  [[ $t == *-* ]] && { days=${t%%-*}; t=${t#*-}; }
  for part in ${(s.:.)t}; do (( total = total * 60 + 10#${part%%.*} )); done
  [[ $t == *.* ]] && (( total += 0.${t##*.} ))
  printf '%.2f' $(( total + days * 86400 ))
}

# Total bytes on disk of the files and folders given. Missing ones count as 0.
_awa_diag_du() {
  local -a found=()
  local f
  local -i kb total=0
  for f in "$@"; do [[ -e $f ]] && found+=("$f"); done
  (( $#found )) && du -sk -- "${found[@]}" 2>/dev/null | while read -r kb f; do (( total += kb )); done
  print -r -- $(( total * 1024 ))
}

# How busy the GPU is, 0-100, or nothing if it can't be read.
_awa_diag_gpu() {
  local -a busy=(/sys/class/drm/card*/device/gpu_busy_percent(N))        # AMD on Linux
  {
    if (( $+commands[nvidia-smi] )); then
      nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits
    elif (( $#busy )); then
      cat $busy
    elif (( $+commands[ioreg] )); then                                   # macOS
      ioreg -r -d 1 -w 0 -c IOAccelerator | grep -o '"Device Utilization %"=[0-9]*' | cut -d= -f2
    fi
  } 2>/dev/null | grep -E '^ *[0-9]+ *$' | sort -rn | head -1 | tr -d ' '
}

# --- measuring AWA's processes ---------------------------------------------------
# These use variables that belong to awa-diagnostics:
#   kind[pid]   server, model or client
#   first[pid]  its CPU seconds when the measurement started
#   last[pid]   its CPU seconds when last seen
#   mem_server, mem_all   highest memory seen, in KB

_awa_diag_sample() {
  local pid ppid rss cpu args line p
  local -A parent=() mem=() secs=() now=()
  local -a words
  ps -axww -o pid= -o ppid= -o rss= -o time= -o args= 2>/dev/null |
  while read -r pid ppid rss cpu args; do
    [[ $pid == <-> && $rss == <-> ]] || continue
    parent[$pid]=$ppid mem[$pid]=$rss secs[$pid]=$cpu
    words=(${=args})
    case ${(L)words[1]:t} in
      (ollama)
        case ${words[2]} in
          (''|serve|-*) now[$pid]=server ;;
          (runner)      now[$pid]=model ;;
        esac ;;                                  # others (ollama run, ...) aren't AWA
      (awa-client) now[$pid]=client ;;
    esac
  done

  # Anything the server started, or that those started, is a model process.
  local -i again=1
  while (( again )); do
    again=0
    for pid ppid in ${(kv)parent}; do
      [[ -z ${now[$pid]} && ${now[$ppid]} == (server|model) ]] && { now[$pid]=model; again=1; }
    done
  done

  local -i server=0 all=0
  for pid p in ${(kv)now}; do
    (( all += mem[$pid] ))
    [[ $p == server ]] && (( server += mem[$pid] ))
    # Linux's ps only gives whole seconds, so read the exact time from /proc.
    if [[ -r /proc/$pid/stat ]] && read -r line < /proc/$pid/stat; then
      words=(${=line##*\) })                     # fields after "pid (name) "
      cpu=$(( (words[12] + words[13]) / clock_ticks ))
    else
      cpu=$(_awa_diag_seconds "${secs[$pid]}")
    fi 2>/dev/null
    kind[$pid]=$p last[$pid]=$cpu
    # Already running when we started: count from here. Started since: from 0.
    (( starting )) && first[$pid]=$cpu
  done
  (( server > mem_server )) && mem_server=$server
  (( all > mem_all )) && mem_all=$all
  return 0
}

_awa_diag_start() {
  kind=() first=() last=() mem_server=0 mem_all=0
  local -i starting=1
  _awa_diag_sample
}

# _awa_diag_cpu SECONDS [KIND]  ->  sets REPLY to the average number of CPU
# threads kept busy over SECONDS, by every AWA process or only those of KIND.
_awa_diag_cpu() {
  local pid
  local -F used=0
  for pid in ${(k)last}; do
    [[ -z $2 || ${kind[$pid]} == $2 ]] && (( used += last[$pid] - ${first[$pid]:-0} ))
  done
  REPLY=$(( $1 > 0 ? used / $1 : 0 ))
}

# --- storage -----------------------------------------------------------------------
# Prints what AWA needs on disk to run, plus its saved data (not the downloaded
# project folder). $1 = bytes of the model inside Ollama,
# or nothing if Ollama couldn't tell us.
_awa_diag_storage() {
  local model=$1 name
  local -a program=()
  if (( $+commands[ollama] )); then
    local bin=${commands[ollama]:A}
    case $bin in
      (*.app/*)    program=("${bin%%.app/*}.app") ;;              # macOS app
      (*/Cellar/*) program=("${bin:h:h}") ;;                      # Homebrew
      (*)          program=("$bin" "${bin:h:h}/lib/ollama") ;;    # Linux
    esac
  fi
  local -a rows=(
    'Model (in Ollama)'               "${model:-0}"
    'Ollama program'                  "$(_awa_diag_du "${program[@]}")"
    'awa-client'                      "$(_awa_diag_du "${commands[awa-client]}")"
    'History and saved explanations'  "$(_awa_diag_du "$AWA_DIR")"
    'Man page flag cache'             "$(_awa_diag_du "${XDG_CACHE_HOME:-$HOME/.cache}/async-ghost")"
    'Keystroke log'                   "$(_awa_diag_du "${KEYCATCH_LOG:-${XDG_STATE_HOME:-$HOME/.local/state}/keycatch.log}")"
  )
  local -F total=0 bytes
  for name bytes in "${rows[@]}"; do (( total += bytes )); done
  local note=""
  [[ -n $model ]] || note=" (without the model in Ollama: size unknown)"
  print -P "%BStorage: $(_awa_diag_size $total)%b$note"
  for name bytes in "${rows[@]}"; do
    (( bytes > 0 )) && printf '  %-32s %9s\n' "$name" "$(_awa_diag_size $bytes)"
  done
  local -F rust=$(_awa_diag_du "${RUSTUP_HOME:-$HOME/.rustup}" "${CARGO_HOME:-$HOME/.cargo}")
  (( rust > 0 )) && print "  Not counted: Rust, $(_awa_diag_size $rust). It's only needed to build awa-client."
  return 0
}

# --- the command ---------------------------------------------------------------------
# The body is in ( ) so it runs in a subshell: nothing it sets leaks into your
# shell, and Ctrl-C stops it cleanly.
awa-diagnostics() (
  emulate -L zsh
  setopt extended_glob no_monitor
  export LC_ALL=C                                # decimal points, not commas
  (( $# )) && { print -u2 "usage: awa-diagnostics"; return 1; }
  (( $+functions[_awa_sql_quote] )) || { print -u2 "awa-diagnostics: load awa-history.plugin.zsh first"; return 1; }

  local url=${AWA_OLLAMA_URL:-http://127.0.0.1:11434} model=${AWA_MODEL:-awa-explain}
  local full=$model; [[ ${model:t} == *:* ]] || full=${model}:latest   # ${}: plain $model:l means "lowercase"
  local -F clock_ticks=$(getconf CLK_TCK 2>/dev/null || print 100)
  local -i threads=$(getconf _NPROCESSORS_ONLN 2>/dev/null || print 1)
  local -F ram=0
  if [[ -r /proc/meminfo ]]; then ram=$(awk '/^MemTotal/ {print $2 * 1024}' /proc/meminfo)
  else ram=$(sysctl -n hw.memsize 2>/dev/null || print 0)
  fi

  print -P "%BAWA diagnostics%b"
  print -r -- "Model:       $model"
  print -r -- "Your system: $threads CPU threads, $(_awa_diag_size $ram 1024) total memory"
  print

  # Ask Ollama about a model: _field tags size, _field ps size_vram
  _field() {
    local json=$(curl -s -m 5 "$url/api/$1" 2>/dev/null)
    sqlite3 -batch :memory: "SELECT json_extract(value, '\$.$2')
      FROM json_each($(_awa_sql_quote "$json"), '\$.models')
      WHERE json_extract(value, '\$.name') = $(_awa_sql_quote "$full");" 2>/dev/null
  }
  local size=$(_field tags size) problem=""

  local -A kind first last
  local -i mem_server=0 mem_all=0 starting=0
  if ! curl -s -f -m 5 "$url/api/version" >/dev/null 2>&1; then
    problem="Ollama isn't running at $url."
  elif [[ -z $size ]]; then
    problem="Ollama doesn't have the $model model. See 'Load the model' in the README."
  elif (( ! $+commands[awa-client] )); then
    problem="awa-client is not installed."
  else
    _awa_diag_start
    [[ -n ${(M)kind:#server} ]] || problem="Ollama answers at $url, but its process isn't visible from here (another computer, or Windows outside WSL?)."
  fi
  if [[ -n $problem ]]; then
    print -r -- "Can't measure CPU and memory: $problem"
    print
    _awa_diag_storage "$size"
    return 1
  fi

  # 1. Make sure the model is loaded. If it wasn't, this is also the slow first answer.
  [[ -t 2 ]] && print -nu2 "measuring, a few seconds..."
  local was_loaded=$(_field ps size) REPLY
  local -F t0=$EPOCHREALTIME load_time
  awa-client explain 'ls -lt' >/dev/null 2>&1 || problem="the model didn't answer."
  load_time=$(( EPOCHREALTIME - t0 ))

  # 2. Idle: the model is loaded but nobody is asking it anything.
  local -F idle_server=0 idle_all=0 busy=0 took=0
  local -i rest_kb=0 idle_kb=0 busy_kb=0 answers=0
  local vram=0 gpu gpu_idle="" gpu_busy="" others=""
  if [[ -z $problem ]]; then
    sleep 0.5                                    # let the last answer settle
    vram=$(_field ps size_vram); vram=${vram:-0}
    t0=$EPOCHREALTIME
    _awa_diag_start
    sleep 2
    _awa_diag_sample
    took=$(( EPOCHREALTIME - t0 ))
    _awa_diag_cpu $took server; idle_server=$REPLY
    _awa_diag_cpu $took;        idle_all=$REPLY
    rest_kb=$mem_server idle_kb=$mem_all
    (( vram > 0 )) && gpu_idle=$(_awa_diag_gpu)

    # 3. Answering: run the tasks in the background and watch. The job prints a
    #    line per answer, then "done" and the time, so the clock stops exactly
    #    when the last answer arrives. `read -t` doubles as the wait.
    local fd line
    _awa_diag_start
    t0=$EPOCHREALTIME
    exec {fd}< <(
      for line in "${AWA_DIAG_TASKS[@]}"; do
        awa-client explain "$line" >/dev/null 2>&1 && print ok
      done
      print "done $EPOCHREALTIME"
    )
    line=""
    while (( EPOCHREALTIME - t0 < 200 )); do
      line=""
      read -t 0.1 -r -u $fd line
      [[ $line == ok ]] && (( ++answers ))
      _awa_diag_sample
      if (( vram > 0 )); then
        gpu=$(_awa_diag_gpu)
        [[ -n $gpu ]] && (( gpu > ${gpu_busy:--1} )) && gpu_busy=$gpu
      fi
      [[ $line == done* ]] && break
    done
    exec {fd}<&-
    (( answers == $#AWA_DIAG_TASKS )) && [[ $line == done* ]] || problem="the model answered only $answers of $#AWA_DIAG_TASKS test commands."
    took=$(( ${${line#done }:-$EPOCHREALTIME} - t0 ))
    _awa_diag_cpu $took; busy=$REPLY
    busy_kb=$mem_all
  fi
  [[ -t 2 ]] && print -nu2 '\r\e[K'
  if [[ -n $problem ]]; then
    print -r -- "Can't measure CPU and memory: $problem"
    print
    _awa_diag_storage "$size"
    return 1
  fi

  # 4. The summary. CPU is a share of the whole computer (100% = every thread busy).
  local row='%-20s %-16s %-16s %s\n'
  _mem() { _awa_diag_size $(( $1 * 1024.0 )) 1024; }
  _pct() { printf '%.1f%%' $(( 100.0 * $1 / threads )); }
  printf $row '' 'Idle' 'Idle' 'Answering'
  printf $row '' '(model unloaded)' '(model loaded)' ''
  printf $row 'CPU' "$(_pct $idle_server)" "$(_pct $idle_all)" "$(_pct $busy) ($(printf %.1f $busy) of $threads threads)"
  printf $row 'Memory' "$(_mem $rest_kb)" "$(_mem $idle_kb)" "$(_mem $busy_kb)"
  if (( vram > 0 )); then
    printf $row 'GPU memory' '0' "$(_awa_diag_size $vram 1024)" "$(_awa_diag_size $vram 1024)"
    printf $row 'GPU (all programs)' '-' "${gpu_idle:-?}%" "${gpu_busy:-?}% at most"
    [[ $OSTYPE == darwin* ]] && print "On Apple Silicon, GPU memory is part of the computer's normal memory."
  else
    print "GPU                  none available to Ollama: the model runs on the CPU"
  fi
  print
  printf 'Speed: %.1fs per answer' $(( took / $#AWA_DIAG_TASKS ))
  [[ -z $was_loaded ]] && printf ', %.1fs for the first one (loads the model)' $load_time
  print
  print "Ollama unloads the model after a while without questions (5 minutes by default)."
  others=$(sqlite3 -batch :memory: "SELECT group_concat(json_extract(value, '\$.name'), ', ')
    FROM json_each($(_awa_sql_quote "$(curl -s -m 5 "$url/api/ps" 2>/dev/null)"), '\$.models')
    WHERE json_extract(value, '\$.name') <> $(_awa_sql_quote "$full");" 2>/dev/null)
  [[ -n $others ]] && print -r -- "Note: Ollama also has $others loaded, and the numbers above include that."
  print
  _awa_diag_storage "$size"
)
