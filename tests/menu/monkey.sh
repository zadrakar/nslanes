#!/bin/bash
# SPDX-License-Identifier: MIT
# monkey.sh – random keys, changes of the terminal's size and of the tunnels against the whole menu in tmux, with a
# stand-in helper (world.sh): no root, no tunnels, no window. After every step the screen must be whole (the right first
# line, one line per tunnel, one thing selected, nothing wrapped or left over); the menu may end only by itself with
# status 0 and the terminal as it was; and no program in a tunnel may end without a "y".
#
# Usage: monkey.sh [STEPS [SEED…]]    default: 25 steps with 8 seeds at once (about 20 s)
# A failure prints its seed and the last keys: monkey.sh STEPS SEED repeats them.
# shellcheck disable=SC2154    # T comes from the environment or from here
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/menu/world.sh
. "$here/world.sh"

if [[ ${1:-} != --one ]]; then
    command -v tmux >/dev/null || { echo "monkey.sh: tmux is missing" >&2; exit 1; }
    steps=${1:-25}; shift || true
    seeds=("$@")
    if (( ! $# )); then for i in 1 2 3 4 5 6 7 8; do seeds+=($(( (RANDOM << 15 | RANDOM) * 10 + i ))); done; fi
    pids=() rc=0
    for seed in "${seeds[@]}"; do "$here/monkey.sh" --one "$steps" "$seed" & pids+=($!); done
    for p in "${pids[@]}"; do wait "$p" || rc=1; done
    (( rc )) || echo "monkey ok (seeds ${seeds[*]})"
    exit "$rc"
fi

steps=$2 seed=$3
T=$(mktemp -d "${TMPDIR:-/tmp}/nslanes-monkey.XXXXXX")
tm() { env -u TMUX TMUX_TMPDIR="$T" tmux -L "nslanes-monkey-$$" -f /dev/null "$@"; }
cleanup() {
    tm kill-server 2>/dev/null
    local p
    while read -r p; do kill "$p" 2>/dev/null; done < <(cat "$T"/progs/* 2>/dev/null)
    rm -rf "${T:?}" 2>/dev/null || { sleep 1; rm -rf "${T:?}"; }    # tmux and the menu may still be ending
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
# the last digit says which kind of run it is: even – never a "y"; 3, 6, 9 – not in UTF-8
kind=$(( seed % 10 )) with_y=1
(( kind % 2 )) || with_y=''
sel='❯'
if (( kind % 3 == 0 && kind )); then export NSLANES_TEST_LOCALE=C; sel='>'; fi
world "$here/../.."
for t in alpha beta slow bad; do tunnel "$t" conf; done
tunnel vpn ovpn; tunnel cable link; tunnel lab link
# a program in alpha from the beginning, there all the time in the runs without "y"
( export NSLANES_TUNNEL=alpha; nslanes_env "$T/bin/nslanes" alpha firefox </dev/null >/dev/null 2>&1 & )

RANDOM=$(( seed % 32768 ))
cols=100 rows=30 history=()
problem() {
    local recent=("${history[@]}")
    (( ${#recent[@]} <= 15 )) || recent=("${recent[@]: -15}")
    echo "monkey.sh: seed $seed, step $step: $*"
    echo "  the last steps: ${recent[*]}"
    echo "  $T/calls: $(tail -n 5 "$T/calls" | paste -sd'|')"
    printf '%s\n' "  | ${screen//$'\n'/$'\n'  | }"
    exit 1
} >&2

# the menu again and again, until the test ends; what it left behind is looked at in between
cat >"$T/loop" <<'S'
trap : INT QUIT
before=$(stty -g)
while :; do
    echo "READY"; nslanes; rc=$?
    [[ $(stty -g) == "$before" ]] && tty=same || tty=changed
    stty "$before"
    echo; echo "ENDED rc=$rc tty=$tty"    # on a line of its own: keys may have been echoed
    read -r _ <"$T/go"
done
S
mkfifo "$T/go"
# shellcheck disable=SC2016    # expanded in the pane
{ printf '#!/bin/bash\nT=%q NSLANES_TEST_LOCALE=%q\n' "$T" "${NSLANES_TEST_LOCALE:-}"; declare -f nslanes_env
  echo 'trap : INT QUIT; nslanes_env T="$T" bash "$T/loop" 2>&1; echo LOOP ENDED $?'; } >"$T/pane"
tm new-session -d -x "$cols" -y "$rows" "exec bash $(printf %q "$T/pane")" \; set -w remain-on-exit on
tm pipe-pane -o "cat >>$(printf %q "$T/raw")"

# settle – waits until the menu shows a screen that does not change, sets screen; asked: it waits for an answer
settle() {
    local last='' i foot
    asked='' ended=''
    for (( i = 0; i < 160; i++ )); do
        screen=$(tm capture-pane -p) || { screen='(tmux is gone)'; problem "no terminal"; }
        ended=$(grep -oE '^(ENDED rc=[0-9]+ tty=(same|changed)|LOOP ENDED)' <<<"$screen" | tail -n 1)
        if [[ -n $ended && $(tm display-message -p '#{alternate_on}') == 0 ]]; then return; fi
        ended=''
        # the keys are in the last line, cut in a narrow terminal; with the seconds after it: it waits for something
        foot=$(grep '[^ ]' <<<"$screen" | tail -n 1)
        if [[ $screen == "$last" && ! $foot =~ (…|\.\.\.)\ [0-9]+\ s$ && $foot =~ ^\ (↑↓|up/|q\ quit|.*y\ yes) ]]; then
            [[ $foot != *'y yes'* ]] || asked=1
            return
        fi
        last=$screen
        sleep 0.08
    done
    problem "the menu shows nothing to do for 13 s"
}

# A wrapped line reaches the last column. tmux alone does not tell: it still calls a line wrapped that was wrapped once
# (drawn for the width before a resize) and has a shorter one in its place now.
whole() {
    local line
    [[ $(grep -c '[^ ]' <<<"$screen") != "$(tm capture-pane -pJ | grep -c '[^ ]')" ]] || return 0
    while IFS= read -r line; do (( ${#line} < cols )) || return 1; done <<<"$screen"
}
look() {    # what holds for every screen
    local first names n
    [[ $(tm display-message -p '#{alternate_on} #{cursor_flag}') == '1 0' ]] || problem "not on its own screen, or with a cursor"
    # (looked at a second time: it may have drawn between the two looks)
    whole || { sleep 0.7; screen=$(tm capture-pane -p); whole; } || problem "a line is wrapped"
    [[ $screen != *'??'* ]] || problem "a character this terminal does not know"
    first=${screen%%$'\n'*}
    if (( cols < 40 || rows < 14 )); then
        [[ $screen == *'too small'* || -n $asked ]] || problem "$cols x $rows is not refused"
        return
    fi
    [[ $screen != *'too small'* ]] || problem "$cols x $rows is refused"
    if [[ $first == ' nslanes'* ]]; then
        [[ $(grep -c 'TUNNEL  *' <<<"$screen") == 1 ]] || problem "not one heading"
        n=0
        for names in "$T"/tunnels/*; do [[ ! -e $names ]] || n=$(( n + 1 )); done
        if (( rows >= 24 )) && [[ $(tm_tunnels) != "$n" ]]; then problem "$n tunnels, but $(tm_tunnels) lines"; fi
        (( ! n )) || one_selected
    elif [[ $first =~ ^\ (alpha|beta|slow|bad|vpn|cable|lab|new)\  ]]; then
        for n in Shell Firefox Start Stop Permanent Proxy; do
            [[ $(grep -cE "^..[1-6]  $n " <<<"$screen") == 1 ]] || problem "the action $n is not there once"
        done
        one_selected
    else problem "an unknown first line"; fi
}
tm_tunnels() { grep -cE '^.{0,2}[0-9]  (alpha|beta|slow|bad|vpn|cable|lab|new) ' <<<"$screen"; }
one_selected() { [[ $(grep -cE "^$sel [0-9]" <<<"$screen") == 1 ]] || problem "not one thing is selected"; }

# --- the steps ---
pick() { picked=${*:$(( RANDOM % $# + 1 )):1}; }
press() { history+=("$*"); tm send-keys "$@"; }
one_key() {
    pick Up Down Down Up Enter Enter Right Left Escape 1 2 3 4 5 6 7 8 9 3 4 5 6 j k h l n n 0 x z Tab Space F1 F5 Delete Home \
        PPage C-Left S-Tab M-x C-a ž '\;' q C-d C-c
    # the ones that end the menu not every time
    [[ $picked != @(q|C-d|C-c) ]] || (( RANDOM % 3 == 0 )) || picked=Down
    press "$picked"
}
change() {    # something happens to the tunnels meanwhile
    pick add remove fail down up odd
    history+=("($picked)")
    case $picked in
        add)    tunnel new conf ;;
        remove) # mostly the one that is open
                pick 1 2 3
                if (( picked > 1 )); then press Escape; press 3; sleep 0.5; screen=$(tm capture-pane -p); fi
                pick new beta vpn lab
                [[ ! ${screen%%$'\n'*} =~ ^\ (new|beta|vpn|lab)\  ]] || picked=${BASH_REMATCH[1]}
                rm -f "$T/tunnels/$picked".*; history+=("$picked") ;;
        fail)   echo failed >"$T/active/beta"; echo $'it broke \e[2J\e]0;x\a' >"$T/run/health/beta.failed" ;;
        down)   rm -f "$T/active/beta" "$T/run/held/beta" ;;
        up)     tunnel beta conf; tunnel vpn ovpn; tunnel lab link ;;
        odd)    printf 'state=stale\ndetail=no answer from the server for 6 min, and a very long text %s\nendpoint=[2001:db8::1]:51820\n' \
                    "$(printf 'word %.0s' {1..40})" >"$T/run/health/alpha" ;;
    esac
    touch "$T/tunnels"
    sleep 2.6    # it looks every 2 s
}
resize() {
    pick 100x30 80x24 60x20 40x14 45x16 140x45 72x15 39x20 80x13 20x5
    cols=${picked%x*} rows=${picked#*x}
    history+=("[$picked]")
    tm resize-window -x "$cols" -y "$rows"
    sleep 0.8
}
no_violation() {
    [[ ! -s $T/raw ]] || ! grep -aqE '(nslanes|bash)[^ ]*: line [0-9]+:' "$T/raw" || problem "an error of bash: $(grep -aE ': line [0-9]+:' "$T/raw" | head -n 1)"
    ! grep -q '^STOPPED UNDER' "$T/calls" || problem "a tunnel went down under a running program"
    [[ -n $with_y ]] || ! grep -q '^ENDED' "$T/calls" || problem "a program was ended, and nobody said y"
}

step=0
for (( ; step < steps; step++ )); do
    settle
    if [[ -n $ended ]]; then
        [[ $ended == 'ENDED rc=0 tty=same' ]] || problem "the menu ended badly: $ended"
        [[ $(tm display-message -p '#{cursor_flag}') == 1 ]] || problem "the cursor stayed hidden"
        history+=("(again)")
        tm send-keys C-l; tm clear-history
        tm send-keys -R; echo go >"$T/go"
        for (( i = 0; i < 60; i++ )); do [[ $(tm display-message -p '#{alternate_on}') == 1 ]] && break; sleep 0.05; done
        continue
    fi
    look
    no_violation
    if [[ -n $asked ]]; then
        # not "x": it has no meaning here, the question must stay
        if [[ -n $with_y ]]; then pick y n q Escape Enter x; else pick n q Escape Enter x; fi
        press "$picked"
        continue
    fi
    case $(( RANDOM % 22 )) in
        0|20) change ;;
        21)   press Escape; press 1; press 4 ;;    # Stop of alpha, where a program runs: chance alone seldom gets there
        1|2)  resize ;;
        3|4)  for (( i = RANDOM % 8 + 2; i; i-- )); do one_key; done ;;    # faster than it draws
        5)    press C-\\; press C-z ;;
        6)    history+=(ESC pause '[B'); tm send-keys -H 1b; sleep 0.1; tm send-keys -H 5b 42 ;;
        7)    [[ -z $with_y ]] || press y ;;
        *)    one_key ;;
    esac
done
settle
[[ -n $ended ]] || look
no_violation
if [[ -z $with_y ]]; then
    p=$(head -n 1 "$T/progs/alpha" 2>/dev/null)
    [[ -n $p && -e /proc/$p ]] || problem "the program in alpha is gone, and nobody said y"
fi
