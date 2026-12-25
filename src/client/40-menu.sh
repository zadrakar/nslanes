# --- interactive menu ----------------------------------------------------------------------------------------
# Two screens: the list of the tunnels and one tunnel with its actions. Drawn from the variables of load_state, read
# again every 2 s and after every action. Every line fits the terminal: a wrapped one would shift the others.
declare -A colour=([good]=10 [warn]=11 [bad]=9 [off]=245 [dim]=245 [accent]=12 [vpn]=14 [port]=13 [text]='')
rows=24 cols=80
scr=() line=''          # the screen being put together, its current line
footer_row=1            # where the keys are: also for questions and progress
sel=0 top=0             # the list: the selected tunnel, the first one shown
item=0                  # one tunnel: the selected action

# cell COLOUR WIDTH TEXT – adds a cell to the line; cell_bold the same in bold
cell() {
    fit "$2" "$3"
    if [[ -n ${colour[$1]} ]]; then line+=$'\e[38;5;'"${colour[$1]}m$fitted"$'\e[0m'; else line+=$fitted; fi
}
cell_bold() { fit "$2" "$3"; line+=$'\e[1;38;5;'"${colour[$1]}m$fitted"$'\e[0m'; }
put() { scr+=("$line"); line=''; }
# put_folded COLOUR TEXT – as many lines as it takes
put_folded() {
    local l
    to_plain "$2"
    fold $(( cols - 2 )) "$plain"
    for l in "${lines[@]}"; do line=' '; cell "$1" "${#l}" "$l"; put; done
}
# put_messages – what the last action said, up to 6 lines
put_messages() {
    local m before=${#scr[@]}
    (( ${#msgs[@]} )) || return 0
    put
    for m in "${msgs[@]}"; do put_folded "${m%% *}" "${m#* }"; done
    (( ${#scr[@]} <= before + 7 )) || scr=("${scr[@]:0:before + 7}")
}
# show KEYS – draws the screen with the keys in its last line, over the old one: no flicker
show() {
    local l out=$'\e[H' n=${#scr[@]}
    (( n < rows )) || n=$(( rows - 1 ))
    for l in "${scr[@]:0:n}"; do out+=$l$'\e[K\r\n'; done
    footer_row=$(( n + 1 ))
    # Ctrl+C can interrupt the writing: not worth a word, the menu ends or draws again
    printf '%s' "$out" 2>/dev/null || true
    show_footer dim "$1"
    printf '\e[J' 2>/dev/null || true    # what is left of the old screen: only after the keys, or their line would blink
    scr=()
}
show_footer() {
    to_plain " $2"
    line=''
    cell "$1" $(( ${#plain} < cols ? ${#plain} : cols - 1 )) "$plain"
    printf '\e[%d;1H%s\e[K' "$footer_row" "$line" 2>/dev/null || true
    line=''
}
menu_ticker() {    # menu_ticker TEXT – in the background, until it is killed
    local start=$EPOCHSECONDS
    trap - EXIT
    while :; do
        show_footer accent "$1 … $(( EPOCHSECONDS - start )) s"
        sleep 1
    done
}
# menu_confirm QUESTION [LIST END] – the keys are always there: LIST is shortened first, then the whole question
menu_confirm() {
    local question keys='  y yes · n no' list=${2:-} end=${3:-} room
    stay=1 cancelled=''
    to_plain "$1"; question=$plain
    to_plain "$list"; list=$plain
    room=$(( cols - 2 - ${#keys} ))    # a space before it, the last column stays free
    (( room > 0 )) || room=0
    if (( ${#question} + ${#list} + ${#end} > room && ${#question} + ${#end} + 4 <= room )); then
        fit $(( room - ${#question} - ${#end} )) "$list"; list=$fitted
    fi
    question+=$list$end
    if (( ${#question} > room )); then fit "$room" "$question"; question=$fitted; fi
    show_footer warn "$question$keys"
    while :; do
        read_key 0.5
        [[ -z $cancelled ]] || key=n    # Ctrl+C
        [[ -z $key ]] || stay=''
        case $key in y|Y) return 0 ;; n|N|q|esc|enter|left|eof) return 1 ;; esac
    done
}

# read_key SECONDS – sets key: up, down, left, right, enter, esc, a character, other, eof (the terminal is gone, or
# Ctrl+D), or nothing (none in time). An arrow is Esc [ A or Esc O A, other keys are longer (F5: Esc [ 1 5 ~): read to the end,
# otherwise the 5 would count as a key. Over ssh the bytes may arrive apart. When a byte comes just as the time is up, read
# fails and has it all the same: it counts.
key=''
read_key() {
    local c seq='' code
    key=''
    IFS= read -rsn1 -d '' -t "$1" key || { (( $? > 128 )) || key=eof; [[ -n $key ]] || return 0; }
    case $key in
        $'\n'|$'\r')      key=enter ;;
        $'\x04')          key=eof ;;
        $'\e')
            key=esc
            IFS= read -rsn1 -d '' -t 0.3 c || [[ -n $c ]] || return 0
            key=other
            if [[ $c == O ]]; then
                IFS= read -rsn1 -d '' -t 0.3 seq || true
            elif [[ $c == '[' ]]; then
                while IFS= read -rsn1 -d '' -t 0.3 c || [[ -n $c ]]; do
                    seq+=$c
                    printf -v code '%d' "'$c"
                    (( code < 64 || code > 126 )) || break
                done
            fi
            case $seq in A) key=up ;; B) key=down ;; C) key=right ;; D) key=left ;; esac ;;
    esac
}
# keys typed while nobody was listening: they were not meant for what is there now
drop_keys() { local _; while IFS= read -rsn1 -d '' -t 0.01 _; do :; done; }

# --- the list ---
draw_list() {
    local i t c more='' avail wide mode progs proxy w
    w=$(( cols < 48 ? cols - 31 : 17 ))
    wide=$(( cols >= 72 )) mode=$(( cols >= 64 ))    # a narrow terminal does without TYPE, then without MODE
    line=' '; cell_bold accent 8 nslanes
    [[ -z $menu_inside ]] || cell warn $(( cols - 10 )) "(this shell is in $menu_inside)"
    put; put
    line='     '
    cell dim 13 TUNNEL; (( ! wide )) || cell dim 5 TYPE
    cell dim 11 STATE; (( ! mode )) || cell dim 10 MODE
    cell dim "$w" PROXY
    progs=$(( cols - 31 - w - (wide ? 5 : 0) - (mode ? 10 : 0) ))    # what the other columns leave
    (( progs >= 8 )) || progs=0
    cell dim "$progs" PROGRAMS
    put

    avail=$(( rows - 7 - (${#unused[@]} ? 2 : 0) ))
    (( avail > 2 )) || avail=2
    (( sel >= top )) || top=$sel
    (( sel < top + avail )) || top=$(( sel - avail + 1 ))
    (( top + avail <= ${#tunnels[@]} )) || top=$(( ${#tunnels[@]} > avail ? ${#tunnels[@]} - avail : 0 ))
    for (( i = top; i < ${#tunnels[@]} && i < top + avail; i++ )); do
        t=${tunnels[i]}
        if (( i == sel )); then cell_bold accent 2 "$sign_sel"; else cell text 2 ''; fi
        cell text 3 "$(( i + 1 ))"
        if [[ ${types[$t]} == link ]]; then c=port; else c=vpn; fi
        cell "$c" 13 "$t"
        (( ! wide )) || cell "$c" 5 "$(type_word "$t")"
        cell "${st_level[$t]}" 11 "${st_word[$t]}"
        (( ! mode )) || cell text 10 "${st_mode[$t]}"
        proxy_text "$t"
        case ${st_proxy[$t]:-} in '') c=dim ;; listening|'in use') c=good ;; *) c=warn ;; esac
        cell "$c" "$w" "$proxy"
        if [[ -n ${st_progs[$t]:-} ]]; then cell text "$progs" "${st_progs[$t]}"; else cell dim "$progs" "$none"; fi
        put
    done
    (( top == 0 )) || more="$top more above"
    (( i == ${#tunnels[@]} )) || more+="${more:+, }$(( ${#tunnels[@]} - i )) more below"
    [[ -z $more ]] || put_folded dim "    $more"
    (( ${#tunnels[@]} )) || put_folded text "$no_tunnels"
    if (( ${#unused[@]} )); then
        put; put_folded warn "$sign_warn $(unused_text "${unused[0]}")$( (( ${#unused[@]} == 1 )) || echo " – and $(( ${#unused[@]} - 1 )) more")"
    fi
    put
    if (( ${#tunnels[@]} )); then show '↑↓ select · Enter open · q quit'; else show 'q quit'; fi
}

# --- one tunnel ---
# tunnel_items TUNNEL – the actions, always the same ones in the same order: items=(NAME…), labels and texts for them.
# The first two do no harm: Enter pressed twice in the list must not stop anything.
items=() labels=() texts=()
tunnel_items() {
    local t=$1 first='' on='[x]' off='[ ]' display=${DISPLAY:-}${WAYLAND_DISPLAY:-}
    [[ ${st_unit[$t]} == active ]] || first='starts the tunnel, '
    [[ ${types[$t]} != conflict ]] || first='not possible: 2 files, '
    items=() labels=() texts=()
    add_item shell Shell "${first}exit brings you back here"
    if ! type -P firefox >/dev/null; then add_item firefox Firefox "not installed"
    elif [[ -z $display ]]; then add_item firefox Firefox "needs a graphical session"
    else add_item firefox Firefox "${first}profile \"$ff_profile\""; fi
    first=''
    # two lines, not one that changes: a tunnel that goes down by itself must not turn Stop into Start under the finger
    case "${types[$t]} ${st_unit[$t]} ${st_mode[$t]}" in
        conflict*)            add_item start Start "not possible: 2 files" ;;
        *' active on demand') add_item start Start "keep it up until you stop it" ;;
        *' active '*)         add_item start Start "it is up already" ;;
        *' activating '*)     add_item start Start "it is starting" ;;
        *' failed '*)         add_item start Start "try again, up until you stop it" ;;
        *)                    add_item start Start "up until you stop it" ;;
    esac
    case ${st_unit[$t]} in
        active|activating)
            if [[ -n ${st_progs[$t]:-} ]]; then add_item stop Stop "ends ${st_progs[$t]}"
            elif [[ ${st_mode[$t]} == 'on demand' ]]; then add_item stop Stop "now – it goes down by itself when nothing uses it"
            else add_item stop Stop "takes the tunnel down"; fi ;;
        *)  add_item stop Stop "it is down" ;;
    esac
    if [[ ${st_mode[$t]} == permanent ]]; then add_item permanent-off Permanent "$on up after every boot"
    else add_item permanent-on Permanent "$off up now and after every boot"; fi
    if [[ -n ${st_port[$t]:-} ]]; then
        [[ ${st_proxy[$t]} != paused ]] || first=' – Start resumes it'
        add_item proxy-off Proxy "$on 127.0.0.1:${st_port[$t]} (SOCKS5), ${st_proxy[$t]}$first"
    else add_item proxy-on Proxy "$off SOCKS5 on 127.0.0.1, for programs outside the tunnel"; fi
    [[ ${types[$t]} == link ]] || return 0
    if [[ -n ${shared[$t]:-} ]]; then add_item port-keep 'Share port' "$on the main network uses it while the tunnel is down"
    else add_item port-share 'Share port' "$off for the main network while the tunnel is down (sudo password)"; fi
}
add_item() { items+=("$1") labels+=("$2") texts+=("$3"); }

draw_tunnel() {
    local t=$1 i type
    case ${types[$t]} in wg) type=WireGuard ;; ovpn) type=OpenVPN ;; link) type='network port' ;; *) type='?' ;; esac
    (( cols >= 60 )) || type=''
    line=' '
    cell_bold accent $(( ${#t} + 3 )) "$t"
    to_plain "${type:+$type · }"; cell text "${#plain}" "$plain"
    cell "${st_level[$t]}" "${#st_word[$t]}" "${st_word[$t]}"
    to_plain " · ${st_mode[$t]}"; cell text "${#plain}" "$plain"
    put
    # the reason of a failure is not repeated when the last message says it
    if [[ -n ${st_detail[$t]} && ! ( ${st_level[$t]} == bad && "${msgs[*]}" == *"${st_detail[$t]}"* ) ]]; then
        if [[ ${st_level[$t]} == good ]]; then put_folded dim "${st_detail[$t]}"; else put_folded "${st_level[$t]}" "${st_detail[$t]}"; fi
    fi
    [[ -z ${st_progs[$t]:-} ]] || put_folded text "running in it: ${st_progs[$t]}"
    # the actions are always on the screen, whatever there is to say above them
    (( ${#scr[@]} <= rows - 2 - ${#items[@]} )) || scr=("${scr[@]:0:rows - 2 - ${#items[@]}}")
    put
    for i in "${!items[@]}"; do
        if (( i == item )); then cell_bold accent 2 "$sign_sel"; else cell text 2 ''; fi
        cell text 3 $(( i + 1 ))
        cell text 12 "${labels[i]}"
        to_plain "${texts[i]}"
        cell dim $(( cols - 18 )) "$plain"
        put
    done
    put_messages
    put
    show '↑↓ select · Enter or number · ← Esc q back'
}

# run_item TUNNEL ACTION
run_item() {
    local t=$1
    msgs=()
    draw_menu "$t"
    case $2 in
        shell)         menu_shell "$t" ;;
        firefox)       menu_firefox "$t" ;;
        start)         do_start "$t" ;;
        stop)          do_stop "$t" ;;
        permanent-*)   do_permanent "$t" "${2#*-}" ;;
        proxy-*)       do_proxy "$t" "${2#*-}" ;;
        port-*)        menu_port "$t" "${2#*-}" ;;
    esac || true    # what went wrong has been reported
}

# menu_up TUNNEL – brings it up for a program, as the program itself would: errors appear in the menu
menu_up() {
    local out rc=0
    [[ ${st_unit[$1]} != active ]] || return 0
    progress "starting $1 (Ctrl+C cancels)"
    out=$(NSLANES_ERRFILE=/dev/null "$self" "$1" true 2>&1 </dev/null) || rc=$?
    progress_end
    (( rc )) || { report_warnings "$out"; return 0; }
    [[ $out != *$'\n'* ]] || report_warnings "${out%$'\n'*}"
    out=${out##*$'\n'}
    report bad "$([[ -n $cancelled ]] && echo "$1: cancelled" || echo "${out#nslanes: }")"
    return 1
}

menu_shell() {
    menu_up "$1" || return 1
    menu_suspend
    (( ! ${#msgs[@]} )) || printf 'nslanes: %s\n' "${msgs[@]#* * }" >&2    # what the start did to other tunnels
    "$self" "$1" || true
    menu_resume
}

menu_firefox() {
    local t=$1 i file
    type -P firefox >/dev/null || { report bad "firefox is not installed"; return 1; }
    [[ -n ${DISPLAY:-}${WAYLAND_DISPLAY:-} ]] || { report bad "Firefox needs a graphical session"; return 1; }
    menu_up "$t" || return 1
    file=$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/nslanes-menu.XXXXXX")
    progress "starting Firefox in $t"
    NSLANES_ERRFILE=$file setsid -f "$self" "$t" firefox </dev/null >/dev/null 2>&1
    # its error, or itself in the tunnel, within a few seconds
    for (( i = 0; i < 30; i++ )); do
        sleep 0.2
        [[ ! -s $file && -z $cancelled ]] || break
        (( i < 5 )) || { load_state; [[ ${st_progs[$t]:-} != *[Ff]irefox* ]] || break; }
    done
    progress_end
    if [[ -s $file ]]; then report bad "Firefox did not start: $(head -c 500 "$file")"
    elif [[ ${st_progs[$t]:-} == *[Ff]irefox* ]]; then report good "Firefox runs in $t"
    else report warn "Firefox was started in $t, but it does not run there (yet)"; fi
    rm -f -- "$file"
}

# an administrator decides: sudo with a password (its prompt and complaints on the terminal)
menu_port() {
    local t=$1 mode=$2 out l
    menu_suspend
    echo "nslanes --port $t $mode – sudo may ask for your password."
    if out=$(sudo "$helper" port "$t" "$mode" 2>&1); then
        while IFS= read -r l; do report good "$l"; done <<<"$out"
    else
        out=${out##*$'\n'}
        [[ $out != sudo:* ]] || out="sudo refused – an administrator decides who has the port (nslanes --port $t $mode)"
        report bad "${out#nslanes: }"
    fi
    menu_resume
    load_tunnels
}

# --- the terminal and the loops ---
tty_saved='' menu_inside='' stay='' msg_word='' loaded=0
# asked for before every drawing, twice a second: a trap for SIGWINCH would make bash's read forget its timeout
term_size() {
    read -r rows cols < <(stty size 2>/dev/null) || true
    [[ $rows =~ ^[1-9][0-9]*$ && $cols =~ ^[1-9][0-9]*$ ]] || rows=24 cols=80
}
# the menu has the terminal's other screen: what was on it before is there again afterwards
# (no Ctrl+Z, Ctrl+\\: the terminal would stay as it is now)
menu_resume()  { stay=''; stty -echo -icanon susp undef quit undef min 1 time 0; printf '\e[?1049h\e[?25l\e[H\e[2J'; }
menu_suspend() {
    stay=1; printf '\e[?1049l\e[?25h'
    # Ctrl+C in the middle of a "while read … done <<<": the EXIT trap runs with the loop's standard input
    [[ -t 0 ]] || exec </dev/tty
    stty "$tty_saved"
}

draw_menu() {    # draw_menu [TUNNEL]
    term_size
    if (( rows < 14 || cols < 40 )); then
        put_folded text "This terminal is too small for the menu (40 x 14)."
        show 'q quit'
    elif [[ -n ${1:-} ]]; then draw_tunnel "$1"
    else draw_list; fi
}
# refresh [now] – the state again, when it is 2 s old
refresh() {
    [[ ${1:-} == now ]] || (( EPOCHSECONDS - loaded >= 2 )) || return 0
    [[ $(tunnels_changed) == "$tunnels_seen" ]] || load_tunnels
    load_state
    loaded=$EPOCHSECONDS
}

menu() {
    local shown=''    # the tunnel whose screen is shown
    in_menu=1
    load_tunnels
    menu_inside=$(ip netns identify $$ 2>/dev/null) || menu_inside=''
    tty_saved=$(stty -g)
    trap menu_suspend EXIT
    # Ctrl+C ends the menu, or only what it waits for: an action, an answer, sudo's password, a shell
    trap '[[ -n $ticker$stay ]] || exit 0; cancelled=1' INT
    menu_resume
    refresh now
    while :; do
        if [[ -n $shown && -z ${types[$shown]:-} ]]; then shown='' msgs=(); fi    # its file has been removed
        # a message about how the tunnel was does not stay beside what it is now
        if [[ -n $shown && ${st_word[$shown]} != "$msg_word" ]]; then
            [[ $msg_word == @(''|stopping) ]] || msgs=()
            msg_word=${st_word[$shown]}
        fi
        (( sel < ${#tunnels[@]} )) || sel=$(( ${#tunnels[@]} ? ${#tunnels[@]} - 1 : 0 ))
        [[ -z $shown ]] || tunnel_items "$shown"
        draw_menu "$shown"
        read_key 0.5
        [[ $key != eof ]] || break
        if [[ -n $shown ]]; then tunnel_key; else list_key || break; fi
        refresh
    done
}
# list_key – status 1: the end
list_key() {
    local n=${#tunnels[@]}
    case $key in
        q) return 1 ;;
        up|k)   (( ! n )) || sel=$(( (sel - 1 + n) % n )) ;;
        down|j) (( ! n )) || sel=$(( (sel + 1) % n )) ;;
        [1-9]|enter|right|l)
            [[ $key != [1-9] ]] || { (( key <= n )) || return 0; sel=$(( key - 1 )); }
            (( ! n )) || { shown=${tunnels[sel]} item=0 msgs=() msg_word=''; } ;;
    esac
    return 0
}
tunnel_key() {
    local n=${#items[@]}
    case $key in
        q|esc|left|h) shown='' msgs=() ;;
        up|k)   item=$(( (item - 1 + n) % n )) ;;
        down|j) item=$(( (item + 1) % n )) ;;
        [1-9]|enter)
            [[ $key != [1-9] ]] || { (( key <= n )) || return 0; item=$(( key - 1 )); }
            run_item "$shown" "${items[item]}"
            refresh now
            msg_word=${st_word[$shown]:-} ;;
    esac
}
