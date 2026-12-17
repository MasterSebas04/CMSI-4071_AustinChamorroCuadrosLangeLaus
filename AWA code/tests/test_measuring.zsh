# tests/test_measuring.zsh
# Tests for the parts of awa-diagnostics that test_diagnostics.zsh doesn't reach:
# which processes count as AWA's, the CPU math, reading the GPU, and storage.

source ${0:A:h}/lib.zsh
source "$AWA_CODE/awa-history.plugin.zsh" >/dev/null
source "$AWA_CODE/awa-diagnostics.plugin.zsh"
mkdir -p $T/bin
export HOME=$T/home RUSTUP_HOME=$T/none CARGO_HOME=$T/none
fake() { print -r -- "#!/bin/sh"$'\n'"$2" > $T/bin/$1; chmod +x $T/bin/$1; rehash }
real_path=($path); path=($T/bin $path)

section "sizes and times"
check "KB"                                     "512 KB" "$(_awa_diag_size 512000)"
check "MB"                                     "43 MB" "$(_awa_diag_size 43000000)"
check "exactly 1 GB"                           "1.0 GB" "$(_awa_diag_size 1000000000)"
check "nothing"                                "0 KB" "$(_awa_diag_size 0)"
check "over an hour (H:MM:SS)"                 "3723.00" "$(_awa_diag_seconds 1:02:03)"
check "leading zeros aren't octal"             "548.09" "$(_awa_diag_seconds 09:08.09)"
check "several days"                           "183845.00" "$(_awa_diag_seconds 2-03:04:05)"

section "disk use (_awa_diag_du)"
mkdir -p "$T/a folder"; dd if=/dev/zero of="$T/a folder/f" bs=1024 count=64 2>/dev/null
one=$(_awa_diag_du "$T/a folder")
check "a folder with a space in its name"      yes "$(yes_if test $one -ge 65536 -a $one -lt 200000)"
check "several are added up, missing ones skipped" $(( one * 2 )) "$(_awa_diag_du "$T/a folder" $T/nope "$T/a folder")"
check "nothing given"                          0 "$(_awa_diag_du)"

# --- which processes are AWA's -----------------------------------------------------------
section "finding AWA's processes (_awa_diag_sample)"
# Process ids are above Linux's limit, so the fake times below are used, not /proc.
fake ps "cat '$T/ps'"
procs() { print -r -- "$1" > $T/ps }
typeset -A kind first last
integer mem_server mem_all starting=0
typeset -F clock_ticks=100
kinds() { local p; for p in ${(ko)kind}; do print -n "${p#900000}=${kind[$p]} "; done }
procs '9000001 1       100 0:10.00 /Applications/Ollama.app/Contents/Resources/ollama serve
9000002 9000001 200 0:20.00 /x/ollama runner --model y
9000003 9000002 300 0:05.00 helper-of-the-runner
9000004 1       400 0:01.00 /home/me/.cargo/bin/awa-client explain ls
9000005 1       999 0:01.00 ollama run llama3
9000006 1       999 0:01.00 vim ollama
9000007 9000006 999 0:01.00 ollama-notes'
_awa_diag_start
check "server, model, the model's children, client" "1=server 2=model 3=model 4=client " "$(kinds)"
check "memory: server only, and all together"  "100 1000" "$mem_server $mem_all"
procs '9000001 1       150 0:12.00 ollama
9000002 9000001 100 0:26.00 ollama runner
9000008 1       10  0:04.00 awa-client explain x'
_awa_diag_sample
check "the highest memory seen is kept"        "150 1000" "$mem_server $mem_all"
_awa_diag_cpu 2; check "CPU: (2s + 6s + 4s of a new process) over 2s = 6 threads" 6 "${REPLY%.*}"
_awa_diag_cpu 2 server; check "CPU of the server alone"   1 "${REPLY%.*}"
_awa_diag_cpu 0; check "no time passed: 0, not an error"  0 "${REPLY%.*}"
procs ''; _awa_diag_start
check "nothing running"                        "0 0 " "$mem_server $mem_all $(kinds)"

section "GPU use (_awa_diag_gpu)"
fake nvidia-smi 'printf "12\n95\n40\n"'
check "several GPUs: the busiest"              95 "$(_awa_diag_gpu)"
fake nvidia-smi 'echo "[N/A]"'
check "can't be read: nothing"                 "" "$(_awa_diag_gpu)"
rm $T/bin/nvidia-smi; rehash
if (( ! $+commands[nvidia-smi] )) && [[ $OSTYPE == darwin* ]]; then
  fake ioreg "echo '  \"PerformanceStatistics\" = {\"Device Utilization %\"=23,\"Other\"=99}'"
  check "macOS"                                23 "$(_awa_diag_gpu)"
fi

# --- the storage table --------------------------------------------------------------------
section "storage (_awa_diag_storage)"
path=($T/bin /usr/bin /bin); rehash
fake ollama ''; fake awa-client ''
storage() { out=$(_awa_diag_storage "$1"); }
has() { [[ $out == *"$1"* ]] }
storage 2000000000
check "total on top, model listed"             "yes yes" "$(yes_if has "Storage: 2.0 GB") $(yes_if has "Model (in Ollama)")"
check "the saved data is counted"              yes "$(yes_if has "History and saved explanations")"
check "empty rows are left out"                "no no" "$(yes_if has "Man page flag cache") $(yes_if has "Keystroke log")"
check "no Rust: not mentioned"                 no "$(yes_if has "Rust")"
storage ""
check "model size unknown: says so"            yes "$(yes_if has "without the model in Ollama: size unknown")"
mkdir -p $XDG_CACHE_HOME/async-ghost; print x > $XDG_CACHE_HOME/async-ghost/ls.flags; print x > $KEYCATCH_LOG
CARGO_HOME="$T/a folder" storage 5
check "cache, key log and Rust show once they exist" "yes yes yes" \
      "$(yes_if has "Man page flag cache") $(yes_if has "Keystroke log") $(yes_if has "Not counted: Rust")"

section "awa-diagnostics can't start"
out=$(awa-diagnostics extra 2>&1); check "extra words: usage" "1 usage: awa-diagnostics" "$? $out"
out=$(unfunction _awa_sql_quote; awa-diagnostics 2>&1)
check "without the history plugin: says so"    "1 awa-diagnostics: load awa-history.plugin.zsh first" "$? $out"
fake curl 'case "$*" in *tags*) echo "{\"models\":[{\"name\":\"awa-explain:latest\",\"size\":5}]}";; esac'
rm $T/bin/awa-client; rehash
out=$(AWA_OLLAMA_URL=http://fake awa-diagnostics 2>&1)
check "no awa-client: says so"                 "1 yes" "$? $(yes_if has "awa-client is not installed.")"
fake awa-client ''
fake curl 'case "$*" in *tags*) echo "{\"models\":[{\"name\":\"mine:7b\",\"size\":5}]}";; esac'
out=$(AWA_MODEL=mine:7b AWA_OLLAMA_URL=http://fake awa-diagnostics 2>&1)
check "a model name with its own tag is found" no "$(yes_if has "doesn't have the mine:7b model")"

summary
