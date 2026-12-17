# tests/pty.zsh
# Helpers for tests that type into a real interactive zsh. Source after lib.zsh.
#
# Nothing here waits a fixed time and hopes: each helper keeps reading the screen
# until what it's waiting for shows up. That matters on macOS, where the shell
# being tested stops and waits whenever its output isn't being read.

zmodload zsh/zpty zsh/datetime zsh/zselect

typeset -g SCREEN=""                    # everything drawn since the last `forget`
typeset -g ENTER=$'\r' RIGHT=$'\e[C' CTRL_U=$'\x15' CTRL_X=$'\x18' BACKSPACE=$'\x7f'

# pty_start RC_TEXT  ->  an interactive zsh whose whole .zshrc is RC_TEXT.
# Each command it runs is written to $T/ran, and each prompt adds a line to $T/prompts.
pty_start() {
  mkdir -p $T/rc
  print -r -- "PS1='> '; PROMPT_EOL_MARK=''; stty cols 200 rows 50
$1
_t_ran()    { print -r -- \"\$1\" >| ${(q)T}/ran }
_t_prompt() { print x >> ${(q)T}/prompts }
preexec_functions+=(_t_ran); precmd_functions+=(_t_prompt)" > $T/rc/.zshrc
  pty_spawn "TERM=xterm ZDOTDIR=${(q)T}/rc zsh -d -i"
  pty_prompts 1 || print -u2 "pty_start: no prompt. Screen: ${(V)SCREEN}"
}

# pty_spawn COMMAND  ->  run COMMAND in a new pseudo-terminal
pty_spawn() {
  : >| $T/ran; : >| $T/prompts; SCREEN=""
  zpty -b sh "$1"
}
pty_stop() { zpty -d sh 2>/dev/null }

# Read whatever has been drawn, without the color and cursor codes.
pump() {
  local chunk
  setopt local_options extended_glob
  while zpty -rt sh chunk 2>/dev/null; do SCREEN+=$chunk; done
  SCREEN=${SCREEN//$'\e'\[[0-9;?]#[a-zA-Z]/}
}
forget() { pump; SCREEN="" }
keys()   { zpty -w -n sh "$1" }

# wait_until SECONDS CONDITION...  ->  keep reading until CONDITION is true
wait_until() {
  local -F end=$(( EPOCHREALTIME + $1 )); shift
  while pump; ! "$@"; do
    (( EPOCHREALTIME > end )) && return 1
    zselect -t 5                          # 0.05s
  done
  return 0
}
on_screen()   { [[ $SCREEN == *"$1"* ]] }
wait_for()    { wait_until ${2:-8} on_screen "$1" }       # wait_for TEXT [SECONDS]
# sees NAME TEXT [SECONDS]  ->  a check that TEXT appears. (Not `$(yes_if wait_for ...)`:
# $( ) is a separate process, so what it reads off the screen would be lost here.)
sees()        { wait_for "$2" $3 && check "$1" yes yes || check "$1" "$2" "${(V)SCREEN}" }
_prompts_ge() { (( $(wc -l < $T/prompts) >= $1 )) }
pty_prompts() { wait_until 10 _prompts_ge $1 }
quiet()       { wait_until ${1:-1} false }                # read for a while, for "never appears" checks

# run COMMAND  ->  type it, press Enter, wait for the next prompt
run() {
  local -i n=$(wc -l < $T/prompts)
  keys "$1$ENTER"
  pty_prompts $(( n + 1 ))
}
last() { print -r -- "$(<$T/ran)" }
