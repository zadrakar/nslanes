#!/bin/bash
# SPDX-License-Identifier: MIT
# render.sh – draws the screens of nslanes' menu with made-up tunnels, without root or tunnels, and checks them: every
# cell under its heading, no line longer than the terminal, the colours of the types, nothing from the names of
# programs or from servers that could control the terminal; in UTF-8 and in a locale without it.
# render.sh --show [COLUMNS]: print the screens instead.
# shellcheck disable=SC2034,SC2154,SC2317,SC2329    # variables of nslanes, which is sourced below
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ ${1:-} != --one ]]; then
    show=
    [[ ${1:-} != --show ]] || { show=1; shift; }
    for l in C.UTF-8 C; do
        for c in ${1:-80 120 70}; do LC_ALL=$l "tests/menu/render.sh" --one "$c" "$show"; done
    done
    [[ -n $show ]] || echo "menu ok"
    exit 0
fi
width=$2 show=$3
set --
# shellcheck source=/dev/null
for part in src/client/[0-8]*.sh; do . "$part"; done

# --- fixtures ---
esc=$'\e[2J\e]0;x\a'
fix() {    # NAME TYPE STATE PERMANENT PROXY PROGRAMS HEALTH DETAIL
    tunnels+=("$1"); types[$1]=$2
    f_state[$1]=$3 f_perm[$1]=$4 f_proxy[$1]=$5 f_progs[$1]=$6 f_health[$1]=$7 f_detail[$1]=$8
}
declare -A f_state=() f_perm=() f_proxy=() f_progs=() f_health=() f_detail=()
long='firefox chromium JDownloader2 curl ssh python3 some-very-long-n transmission-gt another-program zsh'
fix a            wg   up     1 off              ''             ok         'handshake 19 s ago'
fix warp         wg   up     1 '1081 listening' firefox        stale      'no answer from the server for 6 min'
fix proton-nl    wg   up     '' '1082 active'   "$long"        starting   'waiting for the first handshake'
fix twelve-chars wg   up     '' '1083 paused'   ''             offline    'no network'
fix ov           ovpn up     '' '65535 closing' "x${esc}y zsh" connecting "reconnecting: $esc"
fix ov2          ovpn failed '' '1084 failed'   ''             unknown    ''
fix old          wg   up     '' off             curl           unknown    'no health data – started by an older nslanes, restart the tunnel'
fix lab          link up     '' off             ''             nocable    'no cable on enp1s0f0'
fix xy           link up     1  off             ''             nolease    'no lease from a DHCP server on enp1s0f0'
fix down1        link down   '' off             ''             unknown    ''
shared[xy]=1
h() { echo "render.sh: the helper was called: $*" >&2; exit 1; }
is_up() { [[ ${f_state[$1]} == up ]]; }
is_failed() { [[ ${f_state[$1]} == failed ]]; }
is_permanent() { [[ -n ${f_perm[$1]} ]]; }
proxy_state() { echo "${f_proxy[$1]}"; }
programs_in() { printable "${f_progs[$1]}"; }
health_of() { health=${f_health[$1]} health_detail=$(printable "$(plain "${f_detail[$1]}")") health_endpoint=162.159.192.1:2408; }

bad=0
complain() { echo "render.sh ($LC_ALL, $width columns): $*" >&2; bad=1; }
strip() { sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g'; }
# whatever is drawn: the width, and only nslanes' own escape codes
common() {    # common NAME SCREEN
    local l
    while IFS= read -r l; do
        (( ${#l} <= width )) || complain "$1: a line of ${#l} characters: $l"
        [[ $l != *[[:cntrl:]]* ]] || complain "$1: control characters left: $(printf '%q' "$l")"
        [[ -n $utf8 || $l != *[![:print:]]* ]] || complain "$1: not ASCII: $l"
    done < <(strip <<<"$2")
    l=$(sed -E 's/\x1b\[(H|J|K|0m|(1;)?38;5;[0-9]+m)//g' <<<"$2")
    [[ $l != *$'\e'* ]] || complain "$1: an escape code that is not nslanes' own"
}

cols=$width msgs=()
ok "warp is up"
fail "proton-nl: tunnel proton-nl is in use (programs or its proxy) and only one proton-* tunnel can run – end them first (journalctl -u nslanes@proton-nl)"
sel=1
screen=$(draw_main)
if [[ -n $show ]]; then printf '%s\n\n' "$(strip <<<"$screen")"; fi
common "main menu" "$screen"
mapfile -t rows < <(strip <<<"$screen")
(( ${#rows[0]} == 13 )) || complain "the frame is ${#rows[0]} characters wide"
head=${rows[3]}
at() { local b=${head%%"$1"*}; echo "${#b}"; }
for i in "${!tunnels[@]}"; do
    t=${tunnels[i]} row=${rows[4 + i]}
    word_of "$t"
    if is_permanent "$t"; then mode=permanent; else mode='on demand'; fi
    p=$(programs_in "$t"); p=${p:-$none}
    for cell in "TUNNEL|$t" "TYPE|${types[$t]}" "STATE|$word" "MODE|$mode" "PROXY|$(proxy_text "$t")" "PROGRAMS|${p:0:4}"; do
        c=$(at "${cell%%|*}") v=${cell#*|}
        [[ ${row:c-1:1} == ' ' && ${row:c:${#v}} == "$v" ]] || complain "main menu: $t: $v is not under ${cell%%|*}: $row"
    done
    if [[ ${types[$t]} == link ]]; then colour=13; else colour=14; fi
    [[ $screen == *"[38;5;${colour}m$t "* ]] || complain "main menu: $t has not the colour $colour"
done
[[ ${rows[5]} == "$sign_sel 2"* ]] || complain "the selected tunnel has no mark"
for t in warp proton-nl twelve-chars ov lab xy; do
    word_of "$t"
    [[ $screen == *"[38;5;11m$word"* ]] || complain "$t: the problem ($word) is not yellow"
done
for t in "${tunnels[@]}"; do
    sel=0
    tunnel_menu_items "$t"
    screen=$(draw_tunnel "$t")
    if [[ -n $show && $t == @(warp|ov|xy) ]]; then printf '%s\n\n' "$(strip <<<"$screen")"; fi
    common "menu of $t" "$screen"
    [[ $(strip <<<"$screen") == *shell*firefox* ]] || complain "menu of $t: shell and firefox are missing"
done
# more than nine tunnels keep their columns too (checked above: ten); a tunnel with two configurations is wider
types[down1]=conflict
common "main menu with a conflict" "$(draw_main)"
# the terminal cannot be read any more: the menu ends, it does not try again as fast as it can
[[ $(read_key 2 </dev/null) == q ]] || complain "read_key at the end of its input does not end the menu"
exit "$bad"
