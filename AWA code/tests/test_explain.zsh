# tests/test_explain.zsh
# Tests for awa-explain.plugin.zsh: where an explanation comes from, the
# destructive-command rules, and the awa-explain / awa-explanations commands.
# awa-client is replaced by a small fake, so Ollama and the model aren't needed.
# (The Ctrl-X e key is in test_interactive.zsh.)

source ${0:A:h}/lib.zsh
unset AWA_MODEL AWA_OLLAMA_URL
source "$AWA_CODE/awa-history.plugin.zsh" >/dev/null
source "$AWA_CODE/awa-explain.plugin.zsh"

mkdir -p $T/bin
path=($T/bin $path)
# client ANSWER [EXIT_CODE]  ->  an awa-client that gives this answer and notes how it was called
client() {
  print -r -- "$1" > $T/answer
  print -r -- "#!/bin/sh
printf '%s|' \"\$@\" >> '$T/calls'; echo \"\$AWA_MODEL \$AWA_OLLAMA_URL\" >> '$T/calls'
cat '$T/answer'; exit ${2:-0}" > $T/bin/awa-client
  chmod +x $T/bin/awa-client; rehash; : >| $T/calls
}
calls() { wc -l < $T/calls | tr -d ' ' }
sql()   { _awa_sql "$1" }
TAB=$'\t'

section "settings"
check "default model"                          awa-explain "$AWA_MODEL"
check "default address"                        "http://127.0.0.1:11434" "$AWA_OLLAMA_URL"
client "x"; _awa_explain_text "settings check" >/dev/null
check "awa-client is told both"                "explain|settings check|awa-explain http://127.0.0.1:11434" "$(<$T/calls)"
check "your own values are kept" "mine http://other" \
      "$(AWA_MODEL=mine AWA_OLLAMA_URL=http://other AWA_DIR=$T/awa2 zsh -fc 'source "$1"; print $AWA_MODEL $AWA_OLLAMA_URL' - "$AWA_CODE/awa-explain.plugin.zsh")"
sql "DELETE FROM explanations;"

# --- where the answer comes from -----------------------------------------------------
section "rule, then saved, then model (_awa_explain_text)"
client "from the model"
for c in ${(k)AWA_SIMPLE}; do
  check "built-in answer: $c"                  "rule$TAB${AWA_SIMPLE[$c]}" "$(_awa_explain_text "$c")"
done
check "extra spaces don't matter"              "rule$TAB${AWA_SIMPLE[ls -la]}" "$(_awa_explain_text "  ls    -la ")"
check "built-in answers never ask the model"   0 "$(calls)"
check "and aren't saved"                       0 "$(sql "SELECT COUNT(*) FROM explanations;")"

check "anything else asks the model"           "model awa-explain${TAB}from the model" "$(_awa_explain_text "du -sh x")"
check "the next time, the saved answer is used" "saved${TAB}from the model" "$(_awa_explain_text "du  -sh   x")"
check "so the model was asked once"            1 "$(calls)"
client "it's a \"quoted\" 100% answer"
_awa_explain_text "echo 'it''s'" >/dev/null
check "quotes survive saving"                  "saved${TAB}it's a \"quoted\" 100% answer" "$(_awa_explain_text "echo 'it''s'")"
client "wipes it"; _awa_explain_text "rm -rf build" >/dev/null
check "saved with whether it's destructive"    "du -sh x=0 rm -rf build=1" \
      "$(sql "SELECT group_concat(command||'='||destructive, ' ') FROM (SELECT * FROM explanations WHERE command NOT LIKE 'echo%' ORDER BY command);")"

section "when there's no answer"
client "" 1
out=$(_awa_explain_text "new cmd"); rc=$?
check "the model can't be reached"             "1 error${TAB}no answer: is Ollama running, with the awa-explain model?" "$rc $out"
check "a failure isn't saved"                  0 "$(sql "SELECT COUNT(*) FROM explanations WHERE command='new cmd';")"
out=$(path=(/usr/bin /bin); rehash; _awa_explain_text "new cmd"); rc=$?
check "awa-client is missing"                  "1 error${TAB}awa-client is not installed" "$rc $out"
client "works alone"
check "works without the history plugin"       "model awa-explain${TAB}works alone" "$(unfunction _awa_sql; _awa_explain_text "new cmd")"

# --- switching models --------------------------------------------------------------------
section "switching models (_awa_explain_check_model)"
saved() { sql "SELECT COUNT(*) FROM explanations;" }
before=$(saved)
_awa_explain_check_model
check "same model: saved answers stay"         "$before" "$(saved)"
AWA_MODEL=other; _awa_explain_check_model
check "new model: the old model's answers go"  0 "$(saved)"
check "the new model is remembered"            other "$(sql "SELECT value FROM settings WHERE key='last_model';")"
AWA_MODEL=awa-explain; _awa_explain_check_model

# --- destructive commands --------------------------------------------------------------------
section "destructive commands (_awa_is_destructive)"
for c in "rm -rf build" "rm -fr build" "rm -Rf build" "rm -r build" "rm   -rf   build" "sudo rm -rf /" \
         "cd x && rm -rf y" "dd if=/dev/zero of=/dev/sda" "mkfs.ext4 /dev/sda1" "echo x > /dev/sda" "echo x >/dev/sda" \
         "chmod -R 777 ." "git reset --hard" "git reset --hard HEAD~1" "git push --force" "git push -f origin main" \
         "git push --force-with-lease" "git push origin main --force" "git push origin main -f" \
         ':(){ :|:& };:' ':() { : | : & }; :' "shutdown -h now" "sudo reboot" "find . -name '*.log' -delete" \
         "shred -u f" "wipefs -a /dev/sda" "kill -9 -1"; do
  check "warns: $c"                            yes "$(yes_if _awa_is_destructive "$c")"
done
for c in "ls -la" "rm file.txt" "rm -i file.txt" "git push" "git push -u origin my-feature" "git push origin bug-fix" "f() { ls; }" "echo a:b" "git reset file" "chmod 644 f" "chmod -R 755 ." \
         "kill -9 123" "find . -name x" "echo hi > out.txt" "dd --help" ""; do
  check "doesn't warn: ${c:-(empty)}"          no "$(yes_if _awa_is_destructive "$c")"
done

# --- the commands ------------------------------------------------------------------------------
section "awa-explain"
client "shows sizes"
untimed() { sed -E 's/[0-9]+\.[0-9]s\]/Ns]/' }       # the time differs every run
check "answer, source and time"                "shows sizes   [model awa-explain Ns]" "$(awa-explain 'du -h y' | untimed)"
check "then from the saved answer"             "shows sizes   [saved Ns]" "$(awa-explain 'du -h y' | untimed)"
check "unquoted words are joined"              "${AWA_SIMPLE[git status]}   [rule Ns]" "$(awa-explain git status | untimed)"
check "a % in the answer is printed as is"     "100%s done   [model awa-explain Ns]" "$(client '100%s done'; awa-explain 'x y' | untimed)"
out=$(awa-explain 'rm -rf z')
check "warns above a destructive command"      yes "$(yes_if test "$out" != "${out#*'!! DESTRUCTIVE !!'*$'\n'}")"
check "doesn't run the command"                no "$(client made; awa-explain "touch $T/oops" >/dev/null; yes_if test -e $T/oops)"
out=$(awa-explain 2>&1); rc=$?
check "nothing given: usage"                   "1 usage: awa-explain '<command>'" "$rc $out"

section "awa-explanations"
sql "DELETE FROM explanations;"
for i in {1..12}; do sql "INSERT INTO explanations VALUES ('cmd-$i', 'text $i', $(( i == 12 )), $(( 1700000000 + i )));"; done
shown() { awa-explanations "$@" | grep -o 'cmd-[0-9]*' | paste -sd' ' - }
check "the last 10, newest first"              "cmd-12 cmd-11 cmd-10 cmd-9 cmd-8 cmd-7 cmd-6 cmd-5 cmd-4 cmd-3" "$(shown)"
check "or as many as asked"                    "cmd-12 cmd-11" "$(shown 2)"
check "shows which are destructive"            "1 cmd-12 text 12" "$(awa-explanations 1 | tail -1 | awk '{$1=$2=""; print}' | sed 's/^ *//')"
out=$(awa-explanations x 2>&1); rc=$?
check "not a number: usage"                    "1 usage: awa-explanations [count]" "$rc $out"
out=$(unfunction _awa_sql; awa-explanations 2>&1); rc=$?
check "without the history plugin: says so"    "1 awa-explanations: history isn't loaded" "$rc $out"

summary
