# tests/test_diagnostics.zsh
# Tests for awa-diagnostics. ps, curl, ollama, awa-client and nvidia-smi are
# replaced by small fakes, so no model is needed and the numbers are known.

source ${0:A:h}/lib.zsh
source "$AWA_CODE/awa-history.plugin.zsh" >/dev/null
source "$AWA_CODE/awa-diagnostics.plugin.zsh"
mkdir -p $T/bin
export HOME=$T RUSTUP_HOME=$T/none CARGO_HOME=$T/none AWA_MODEL=awa-explain AWA_OLLAMA_URL=http://fake

fake() { print -r -- "#!/bin/sh"$'\n'"$2" > $T/bin/$1; chmod +x $T/bin/$1 }
path=($T/bin $path)

# Process ids are above Linux's limit, so /proc never has them and ps's times are used.
# The vim line and `ollama run` must not be counted.
fake ps 'cat <<END
9000001 1       51200   0:10.00 /usr/local/bin/ollama serve
9000002 9000001 1048576 5:00.00 /usr/local/lib/ollama/llama-server --model x
9000003 1       999999  9:00.00 vim ollama serve
9000004 1       999999  0:01.00 ollama run other
END'
fake ollama ''
fake awa-client 'exit 0'
fake nvidia-smi 'echo 37'
fake_ollama() {   # fake_ollama MODELS_INSTALLED MODELS_LOADED
  fake curl "case \"\$*\" in
    *api/tags*) echo '{\"models\":[$1]}' ;;
    *api/ps*)   echo '{\"models\":[$2]}' ;;
  esac"
}
AWA='{"name":"awa-explain:latest","size":1600000000,"size_vram":0}'
AWA_GPU='{"name":"awa-explain:latest","size":1600000000,"size_vram":1073741824}'
OTHER='{"name":"llama3:8b","size":5,"size_vram":0}'
row() { print -r -- ${(j: :)${=${(M)${(f)out}:#$~1*}}} }    # the line starting with $1, single spaces
has() { [[ $out == *"$1"* ]] }
rehash

section "helpers"
check "disk sizes count in 1000s"          "1.6 GB"   "$(_awa_diag_size 1646572705)"
check "memory sizes count in 1024s"        "1.0 GB"   "$(_awa_diag_size 1073741824 1024)"
check "macOS CPU time"                     "62.50"    "$(_awa_diag_seconds 1:02.50)"
check "Linux CPU time"                     "69.00"    "$(_awa_diag_seconds 00:01:09)"
check "CPU time over a day"                "86409.00" "$(_awa_diag_seconds 1-00:00:09)"
check "a missing file takes no space"      "0"        "$(_awa_diag_du $T/nope)"

section "normal run"
fake_ollama "$AWA" "$AWA"
out=$(awa-diagnostics 2>&1); rc=$?
check "succeeds"                                      "0" "$rc"
check "memory: server alone, then with the model"     "Memory 50 MB 1.0 GB 1.0 GB" "$(row Memory)"
check "idle processes show no CPU use"                "CPU 0.0% 0.0% 0.0%" "${$(row CPU)%% \(*}"
check "says the GPU isn't used"                       "yes" "$(yes_if has 'none available to Ollama')"
check "lists the model's size"                        "Model (in Ollama) 1.6 GB" "$(row '  Model')"
check "no note about other models"                    "no" "$(yes_if has 'Note:')"
check "nothing is saved as an explanation"            "0" "$(_awa_sql 'SELECT COUNT(*) FROM explanations;')"

section "GPU and other models"
fake_ollama "$AWA_GPU" "$AWA_GPU,$OTHER"
out=$(awa-diagnostics 2>&1)
check "shows GPU memory"                              "GPU memory 0 1.0 GB 1.0 GB" "$(row 'GPU memory')"
check "shows how busy the GPU is"                     "GPU (all programs) - 37% 37% at most" "$(row 'GPU \(all')"
check "warns when another model is loaded"            "yes" "$(yes_if has 'llama3:8b loaded')"

section "problems: says what's wrong, still shows storage"
problem() {   # problem NAME EXPECTED_TEXT
  out=$(awa-diagnostics 2>&1); rc=$?
  check "$1" "1 yes yes" "$rc $(yes_if has "$2") $(yes_if has 'Storage:')"
}
fake_ollama "$OTHER" ""
problem "model not installed"   "doesn't have the awa-explain model"
fake_ollama "$AWA" "$AWA"
fake awa-client 'exit 1'
problem "model doesn't answer"  "the model didn't answer"
fake ps 'echo "9000003 1 999 9:00.00 vim"'
problem "Ollama's process isn't visible" "isn't visible from here"
fake curl 'exit 7'
problem "Ollama is off"         "Ollama isn't running"

summary
