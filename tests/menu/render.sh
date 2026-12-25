#!/bin/bash
# SPDX-License-Identifier: MIT
# render.sh – draws the screens of nslanes' menu from made-up tunnels, without root or tunnels, and checks them: every
# cell under its heading, no screen larger than the terminal, what is selected always visible, the colours, nothing from
# programs or servers that could control the terminal; in UTF-8 and in a locale without it. Then the keys: one key for
# every sequence of bytes a terminal sends.
# render.sh --show [COLUMNS [ROWS]]: print the screens instead.
# shellcheck disable=SC2034,SC2154,SC2317,SC2329    # variables and functions of nslanes, which is read below
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ ${1:-} != --one ]]; then
    if [[ ${1:-} == --show ]]; then
        for l in C.UTF-8 C; do LC_ALL=$l tests/menu/render.sh --one show "${2:-80}" "${3:-24}"; done
        exit 0
    fi
    pids=() rc=0
    for l in C.UTF-8 C; do
        LC_ALL=$l tests/menu/render.sh --one keys & pids+=($!)
        for c in 40 60 70 80 120; do LC_ALL=$l tests/menu/render.sh --one screens "$c" & pids+=($!); done
    done
    for p in "${pids[@]}"; do wait "$p" || rc=1; done
    (( rc )) || echo "menu ok"
    exit "$rc"
fi
what=$2 width=${3:-80} height=${4:-24}
set --
# shellcheck source=/dev/null
for part in src/client/[0-8]*.sh; do . "$part"; done
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# never the real ones
h() { complain "the helper was called: $*"; }
sudo() { complain "sudo was called: $*"; }
# the size is the one to test
term_size() { :; }

bad=0 cols=$width rows=$height
declare -A said=()
complain() {    # the same (by its beginning) once, and no more than ten: one mistake shows on many screens
    local what=$*
    bad=1
    [[ -z ${said[${what:0:28}]:-} ]] && (( ${#said[@]} < 10 )) || return 0
    said[${what:0:28}]=1
    echo "render.sh ($LC_ALL, $cols x $rows): $*" >&2
}

# --- made-up tunnels ---
clear_tunnels() {
    tunnels=() types=() shared=() unused=() msgs=() sel=0 top=0 item=0
    st_unit=() st_word=() st_level=() st_detail=() st_mode=() st_port=() st_proxy=() st_progs=()
}
add() {    # add NAME TYPE UNIT LEVEL STATE MODE PROXY PROGRAMS DETAIL – PROXY: "PORT what it does" or empty
    tunnels+=("$1")
    types[$1]=$2 st_unit[$1]=$3 st_level[$1]=$4 st_word[$1]=$5 st_mode[$1]=$6 st_detail[$1]=$9
    [[ -z $7 ]] || st_port[$1]=${7%% *} st_proxy[$1]=${7#* }
    [[ -z $8 ]] || st_progs[$1]=$8
}
long='firefox, chromium, JDownloader2, curl, ssh, python3, some-very-long-n, transmission-gt, another-program, zsh'
all_kinds() {
    clear_tunnels
    add a            wg       active     good up         permanent   ''             ''      'handshake 19 s ago · server 162.159.192.1:2408'
    add warp         wg       active     warn 'no reply' permanent   '1081 listening' firefox 'no answer from the server for 6 min · server 162.159.192.1:2408'
    add proton-nl    wg       active     warn 'no reply' 'on demand' '1082 in use'  "$long" 'peer 2 of 2, nl-1.vpn.example: no answer from the server for 6 min · server [2606:4700:d0::a29f:c001]:2408'
    add twelve-chars wg       active     warn offline    'by hand'   '1083 paused'  ''      'no network · server [2606:4700:d0::a29f:c001]:2408'
    add ov           ovpn     active     warn connecting 'on demand' '65535 no tunnel' zsh  'connecting to vpn.example.com'
    add ov2          ovpn     failed     bad  failed     'on demand' '1084 failed'  ''      'the server did not answer in time'
    add ov3          ovpn     activating warn starting   permanent   ''             ''      ''
    add two          conflict inactive   bad  '2 files'  'on demand' ''             ''      'several files in /etc/nslanes/tunnels are called two – keep one of them'
    add lab          link     active     warn 'no cable' 'on demand' ''             ''      'no cable on enp1s0f0'
    add xy           link     inactive   off  down       permanent   ''             ''      ''
    shared[xy]=1
}
many() {    # many N
    local i
    clear_tunnels
    for (( i = 1; i <= $1; i++ )); do add "tunnel-$i" wg inactive off down 'on demand' '' '' ''; done
}

# --- drawing ---
sgr=$'\e\\[(0|(1;)?38;5;[0-9]+)m'
# draw COMMAND… – runs it in this shell (it remembers what it scrolled) and sets raw, foot and screen, the lines without
# colours; then checks what holds for every screen
draw() {
    local l rest
    "$@" >"$tmp/raw"
    raw=$(<"$tmp/raw")
    mapfile -t screen < <(sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g; s/\r$//' "$tmp/raw")
    foot=${screen[-1]}
    unset 'screen[-1]'
    (( footer_row == ${#screen[@]} + 1 && footer_row <= rows )) ||
        complain "$*: ${#screen[@]} lines and the keys in line $footer_row"
    for l in "${screen[@]}" "$foot"; do
        (( ${#l} <= cols )) || complain "$*: a line of ${#l} characters: $l"
        [[ $l != *[![:print:]]* ]] || complain "$*: control characters, or not ASCII: $(printf '%q' "$l")"
    done
    # nslanes' own escape codes, nothing else: home, clear the rest of the line, the keys' line, colours, and the rest
    # of the screen cleared at the very end: before the keys it would make them blink
    rest=$(sed -E "s/$sgr//g; s/^\x1b\[H//; \$s/\x1b\[J\$//; s/\x1b\[K(\r?)\$/\1/; s/^\x1b\[$footer_row;1H//; s/\r\$//" "$tmp/raw")
    [[ $rest != *[$'\e\r']* ]] || complain "$*: a control code that is not nslanes' own: $(printf '%q' "$rest")"
}
line_with() {    # line_with TEXT – sets found to the first line that has it
    found=
    for found in "${screen[@]}"; do [[ $found != *"$1"* ]] || return 0; done
    found=
    return 1
}
text_has() {    # text_has TEXT – somewhere on the screen, folded or not
    local l all=''
    for l in "${screen[@]}"; do l=${l#"${l%%[! ]*}"} all+=" ${l%"${l##*[! ]}"}"; done
    [[ ${all// /} == *"${1// /}"* ]]
}

# --- the list ---
colour_of() { case $1 in good) echo 10 ;; warn) echo 11 ;; bad) echo 9 ;; off) echo 245 ;; esac; }
check_columns() {
    local i t head row c v cell list progs
    all_kinds
    rows=50 sel=1
    draw draw_list
    head=${screen[2]}
    list="TUNNEL STATE PROXY"
    (( cols < 64 )) || list+=" MODE PROGRAMS"
    (( cols < 72 )) || list+=" TYPE"
    for c in $list; do [[ $head == *" $c"* ]] || complain "the heading $c is missing: $head"; done
    for i in "${!tunnels[@]}"; do
        t=${tunnels[i]} row=${screen[3 + i]}
        proxy_text "$t"
        (( cols >= 47 )) || proxy=${proxy:0:6}    # there is no room for all of it
        progs=${st_progs[$t]:-$none}
        for cell in "TUNNEL|$t" "TYPE|$(type_word "$t")" "STATE|${st_word[$t]}" "MODE|${st_mode[$t]}" "PROXY|$proxy" "PROGRAMS|${progs:0:4}"; do
            v=${cell#*|} c=${head%%" ${cell%%|*}"*}
            [[ $c != "$head" ]] || continue    # a narrow terminal does without this column
            c=$(( ${#c} + 1 ))
            [[ ${row:c-1:1} == ' ' && ${row:c:${#v}} == "$v" ]] || complain "$t: $v is not under ${cell%%|*}: $row"
        done
        [[ $row == ?" $(( i + 1 )) "* ]] || complain "$t has not the number $(( i + 1 )): $row"
        if [[ ${types[$t]} == link ]]; then c=13; else c=14; fi
        [[ $raw == *$'\e[38;5;'"${c}m$t "* ]] || complain "$t has not the colour $c"
        fit 11 "${st_word[$t]}"
        [[ $raw == *$'\e[38;5;'"$(colour_of "${st_level[$t]}")m$fitted"* ]] || complain "$t: ${st_word[$t]} has not the colour of ${st_level[$t]}"
    done
    [[ ${screen[4]} == "$sign_sel 2"* ]] || complain "the selected tunnel has no mark"
    menu_inside=warp
    draw draw_list
    text_has '(this shell is in warp)' || complain "the list does not say which tunnel this shell is in"
    menu_inside=
}

# the selected tunnel is on the screen, and what is said about the others adds up
check_selected() {
    local l marks=0 shown=0 above=0 below=0 n=${#tunnels[@]}
    draw draw_list
    for l in "${screen[@]}"; do
        [[ $l != "$sign_sel $(( sel + 1 )) "*"${tunnels[sel]} "* ]] || marks=$(( marks + 1 ))
        [[ ! $l =~ ^..[0-9]+\ .*tunnel- ]] || shown=$(( shown + 1 ))
        [[ ! $l =~ ([0-9]+)\ more\ above ]] || above=${BASH_REMATCH[1]}
        [[ ! $l =~ ([0-9]+)\ more\ below ]] || below=${BASH_REMATCH[1]}
    done
    (( marks == 1 )) || complain "$n tunnels: the selected one, $(( sel + 1 )), is not visible once but $marks times"
    (( above + shown + below == n )) || complain "$n tunnels: $above above + $shown + $below below"
}
check_scrolling() {
    local n extra
    for rows in 14 24 50; do
        for n in 3 9 30; do
            for extra in '' 1; do
                many "$n"
                if [[ -n $extra ]]; then
                    unused=(name-that-is-too-long.conf 'Another One.ovpn')
                fi
                # down one by one in the smallest, otherwise in jumps; back up again
                if (( rows == 14 )) && [[ -z $extra ]]; then for (( sel = 0; sel < n; sel++ )); do check_selected; done; fi
                for sel in 0 $(( n / 2 )) $(( n - 1 )) $(( n - 2 )) 0; do check_selected; done
            done
        done
    done
    rows=50; many 9; draw draw_list
    ! line_with ' more ' || complain "nine tunnels fit in 50 lines, but: $found"
}
check_list_texts() {
    local n l
    for rows in 14 24; do
        clear_tunnels
        draw draw_list
        to_plain "$no_tunnels"
        text_has "$plain" || complain "without tunnels the list does not say what to do"
        many 3
        unused=('Bad Name.conf')
        draw draw_list
        text_has 'Bad Name.conf is not used' || complain "a file that is not used is not mentioned"
        ! text_has ' more' || complain "one file that is not used, but more of them are mentioned"
        unused+=(b.conf c.conf)
        draw draw_list
        text_has 'and 2 more' || complain "the other files that are not used are not mentioned"
    done
}

# --- one tunnel ---
check_tunnel() {
    local t i l marks want
    for t in "${tunnels[@]}"; do
        # always the same actions with the same numbers: a key must not mean something else a moment later
        tunnel_items "$t"
        want='shell firefox start stop permanent-(on|off) proxy-(on|off)'
        [[ ${types[$t]} != link ]] || want+=' port-(keep|share)'
        [[ ${items[*]} =~ ^$want$ ]] || complain "$t: other actions, or in another order: ${items[*]}"
        for (( item = 0; item < ${#items[@]}; item++ )); do
            draw draw_tunnel "$t"
            marks=0
            for l in "${screen[@]}"; do [[ $l != "$sign_sel $(( item + 1 )) "*"${labels[item]} "* ]] || marks=$(( marks + 1 )); done
            (( marks == 1 )) || complain "$t: the selected action, ${labels[item]}, is visible $marks times"
        done
        item=0
        draw draw_tunnel "$t"
        [[ ${screen[0]} == " $t "*"${st_word[$t]}"*"${st_mode[$t]}"* ]] || complain "$t: name, state and mode are not in the first line: ${screen[0]}"
        if (( rows > 14 )); then
            to_plain "${st_detail[$t]}"
            text_has "$plain" || complain "$t: the detail is not there: $plain"
            [[ -z ${st_progs[$t]:-} ]] || text_has "running in it: ${st_progs[$t]}" || complain "$t: its programs are not there"
            i=0
            for l in "${screen[@]}"; do [[ ! $l =~ ^..([0-9])\ +([A-Z][a-z\ ]+)\  ]] || i=$(( i + 1 )); done
            (( i == ${#items[@]} )) || complain "$t: $i of ${#items[@]} actions are visible"
        fi
    done
}
check_messages() {    # folded, each line in the colour of its level, at most six
    local n
    all_kinds; tunnel_items proton-nl
    rows=50 msgs=("good $sign_ok short" "warn $sign_warn $long")
    draw draw_tunnel proton-nl
    text_has "$sign_warn $long" || complain "a long message is not complete"
    msgs=("bad $sign_bad $long, $long, $long, $long, $long, $long, $long, $long")
    draw draw_tunnel proton-nl
    n=$(grep -c $'^ \e\\[38;5;9m' "$tmp/raw") || true
    fold $(( cols - 2 )) "${msgs[0]#* }"
    (( n == (${#lines[@]} < 6 ? ${#lines[@]} : 6) )) || complain "a very long message takes $n lines"
    msgs=()
}
check_items() {    # the texts tell what the action does now
    all_kinds
    tunnel_items warp
    [[ ${texts[2]} == 'it is up already' && ${texts[3]} == *firefox* && ${items[4]} == permanent-off && ${items[5]} == proxy-off && ${texts[5]} == *1081* ]] ||
        complain "warp: ${items[*]} / ${texts[*]}"
    tunnel_items ov2
    [[ ${texts[2]} == 'try again'* && ${texts[3]} == 'it is down' && ${items[4]} == permanent-on ]] || complain "ov2: ${items[*]} / ${texts[*]}"
    tunnel_items xy; [[ ${items[6]} == port-keep ]] || complain "xy is shared: ${items[*]}"
    tunnel_items lab; [[ ${items[6]} == port-share ]] || complain "lab is not shared: ${items[*]}"
}
check_question() {    # both keys are always there: the programs are shortened first, then the question
    local t
    for t in a twelve-chars; do
        for l in "$long" zsh; do
            footer_row=1
            menu_confirm "Stop $t? This ends " "$l" . <<<y >"$tmp/raw" || complain "y is not a yes"
            foot=$(sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' "$tmp/raw")
            to_plain 'y yes · n no'
            [[ $foot == " Stop $t?"*"  $plain" ]] || complain "a question without its keys or its tunnel: $foot"
            (( ${#foot} < cols )) || complain "a question of ${#foot} characters: $foot"
            (( cols < 60 )) || [[ $foot == *"This ends ${l:0:3}"*".  "* ]] || complain "a question without the programs: $foot"
        done
    done
    menu_confirm "Stop a? This ends " zsh . <<<n >/dev/null && complain "n is a yes"
    return 0
}
check_foreign() {    # whatever a server says (names of programs are cleaned when they are read: tests/unit/client.sh)
    local esc=$'\e[2J\e]0;x\a\r\n\x01\xc2\x9b'    # the last one: U+009B, the same as Esc [
    all_kinds
    st_detail[ov]="connecting: $esc" msgs=("bad $sign_bad $esc")
    unused=("$esc.conf")
    rows=50
    draw draw_list
    tunnel_items ov
    draw draw_tunnel ov
}

# --- keys ---
keys_of() {    # keys_of COMMAND… – every key read_key makes of its output, until the end
    local got=''
    "$@" | {
        while :; do
            read_key 3
            got+="${got:+ }${key:-none}"
            [[ $key != eof ]] || break
        done
        echo "$got"
    }
}
expect_keys() {    # expect_keys NAME WANTED BYTES… – a number between them is a pause
    local got
    got=$(keys_of feed "${@:3}")
    [[ $got == "$2 eof" ]] || complain "key $1: expected '$2 eof', got '$got'"
}
feed() {
    local b
    for b; do if [[ $b == 0.* ]]; then sleep "$b"; else printf '%b' "$b"; fi; done
}
check_keys() {
    local pids=() p
    # name, wanted keys, bytes: all at the same time, some of them wait
    while IFS='|' read -r name want bytes; do
        ( read -ra bytes <<<"$bytes"; expect_keys "$name" "$want" "${bytes[@]}"; exit "$bad" ) &
        pids+=($!)
    done <<'LIST'
Up|up|\e[A
Down|down|\e[B
Right|right|\e[C
Left|left|\e[D
Up (application mode)|up|\eOA
Down (application mode)|down|\eOB
F1|other|\eOP
F5|other|\e[15~
Delete|other|\e[3~
Ctrl+Up|other|\e[1;5A
Shift+Tab|other|\e[Z
Alt+x|other|\ex
Esc|esc|\e
Esc, then x|esc x|\e 0.5 x
an arrow in pieces|up|\e 0.1 [ 0.1 A
F5 in pieces|other|\e[1 0.1 5 0.1 ~
an arrow, then q|up q|\e[Aq
F5, then a number|other 3|\e[15~3
two arrows|up down|\e[A\e[B
Enter|enter|\r
Enter as newline|enter|\n
a letter|q|q
a number|5|5
nothing at all, then a letter|x|0.2 x
LIST
    [[ $(keys_of feed '\x04') == eof ]] || complain "Ctrl+D does not end the menu"
    if [[ -n $utf8 ]]; then expect_keys 'a UTF-8 character' 'ž' '\xc5\xbe'
    else [[ $(keys_of feed '\xc5\xbe' | wc -w) == 3 ]] || complain "a UTF-8 character in the locale C: not two bytes"; fi
    for p in "${pids[@]}"; do wait "$p" || bad=1; done
    # none in time is no key; the end of the input is one, at once: the menu must not try again as fast as it can
    p=$(sleep 1 | { read_key 0.1; echo "'$key'"; })
    [[ $p == "''" ]] || complain "no key in time: $p"
    p=$(read_key 5 </dev/null; echo "$key")
    [[ $p == eof || $(read_key 5 </dev/null; echo "$key") == eof ]] || complain "the end of the input: '$p'"
    # a key that comes just as the time is up: read reports the time-out, but has the key
    for p in $'\e|esc' $'\r|enter' 'q|q'; do
        [[ $(late=${p%|*}
             read() { [[ -n $late ]] || { builtin read -r "$@"; return; }; printf -v "${!#}" %s "$late"; late=''; return 142; }
             read_key 0.5 < <(sleep 0.5); echo "$key") == "${p#*|}" ]] || complain "a key at the last moment is lost: ${p#*|}"
    done
    p=$(feed 'abc\e[A' | { sleep 0.1; drop_keys; read_key 1; echo "$key"; })
    [[ $p == eof ]] || complain "drop_keys left $p"
}
# what the keys do, without drawing
press() { for key; do if [[ -n $shown ]]; then tunnel_key; else list_key || shown=END; fi; done; }
check_menu_keys() {
    local shown='' ran=''
    run_item() { ran+="$1:$2 "; }
    refresh() { :; }
    all_kinds
    press up;                [[ $sel == 9 ]] || complain "up from the first tunnel: $sel"
    press down down;         [[ $sel == 1 ]] || complain "down over the end: $sel"
    press other esc '' x;    [[ $sel == 1 && -z $shown ]] || complain "a key without a meaning did something"
    press 4;                 [[ $shown == twelve-chars && $item == 0 ]] || complain "4 opens $shown"
    press q;                 [[ -z $shown && $sel == 3 ]] || complain "q does not go back to the list"
    # Enter pressed twice opens a shell, nothing else
    sel=1; press enter; tunnel_items "$shown"; press enter
    [[ $ran == 'warp:shell ' ]] || complain "Enter twice: $ran"
    ran=''; press 9;         [[ -z $ran ]] || complain "a number without an action: $ran"
    press 4 up up enter;     [[ $ran == 'warp:stop warp:firefox ' ]] || complain "4, up, up, Enter: $ran"
    press left q;            [[ $shown == END ]] || complain "q in the list does not end the menu"
    shown='' sel=0; clear_tunnels
    press up down enter 1;   [[ -z $shown && $sel == 0 ]] || complain "without tunnels: $shown, $sel"
}

# Firefox and a graphical session, whatever this machine has
mkdir "$tmp/bin"
printf '#!/bin/sh\n' >"$tmp/bin/firefox"
chmod +x "$tmp/bin/firefox"
PATH=$tmp/bin:$PATH DISPLAY=:0
case $what in
    keys)
        check_keys
        check_menu_keys ;;
    screens)
        check_columns
        check_scrolling
        check_list_texts
        for rows in 14 24 50; do all_kinds; check_tunnel; done
        DISPLAY='' WAYLAND_DISPLAY=''; check_tunnel; DISPLAY=:0
        msgs=("bad $sign_bad $long"); rows=24; check_tunnel
        check_items
        check_messages
        check_question
        check_foreign
        # too small for anything: only that is said
        all_kinds; rows=13; draw draw_menu; text_has 'too small' || complain "13 lines are not refused"
        rows=24 cols=39; draw draw_menu; text_has 'too small' || complain "39 columns are not refused" ;;
    show)
        all_kinds
        unused=('Bad Name.conf') sel=1
        report() { msgs+=("$1 ${sign[$1]} $2"); }
        report good 'warp is up'
        report bad "proton-nl: only one proton-* tunnel can run at a time, and proton-de is in use – stop it first: nslanes --stop proton-de"
        draw draw_list; printf '%s\n' "${screen[@]}" "$foot" ''
        msgs=()
        for t in warp proton-nl ov2 xy; do tunnel_items "$t"; draw draw_tunnel "$t"; printf '%s\n' "${screen[@]}" "$foot" ''; done
        many 30; sel=20; draw draw_list; printf '%s\n' "${screen[@]}" "$foot" '' ;;
esac
exit "$bad"
