# --- interactive menu ----------------------------------------------------------------------------------------
G=10 Y=11 R=9 DIM=245 ACC=12          # 256-colour palette: green, yellow, red, grey, accent
VPN=14 PORT=13                        # names and types: VPN tunnels cyan, network ports magenta
paint() {                             # paint COLOUR [bold] TEXT
    local c=$1 b=
    if [[ $2 == bold ]]; then b='1;'; shift; fi
    printf '\e[%s38;5;%sm%s\e[0m' "$b" "$c" "$2"
}
pad() { printf '%s%*s' "$1" $(( $2 > ${#1} ? $2 - ${#1} : 0 )) ''; }    # by characters (printf counts bytes: —)
# cut WIDTH TEXT – at most WIDTH characters, the last ones "…" when something is missing
cut_to() { if (( ${#2} <= $1 )); then printf '%s' "$2"; else printf '%s%s' "${2:0:$(( $1 > ${#dots} ? $1 - ${#dots} : 0 ))}" "$dots"; fi; }
# fold WIDTH TEXT – lines=(…) of at most WIDTH characters, broken at spaces where possible
lines=()
fold_to() {
    local w=$1 rest=$2 i
    lines=()
    while (( ${#rest} > w )); do
        for (( i = w; i > w / 2; i-- )); do [[ ${rest:i:1} != ' ' ]] || break; done
        (( i > w / 2 )) || i=$w
        lines+=("${rest:0:i}")
        rest=${rest:i}
        rest=${rest# }
    done
    lines+=("$rest")
}
# The width of the terminal: every line must fit, a wrapped one would shift the redraw (home, then line by line)
cols=80
term_width() {
    local w
    read -r _ w < <(stty size 2>/dev/null) || w=
    [[ $w =~ ^[1-9][0-9]*$ ]] && cols=$w || cols=80
}
# messages: "COLOUR TEXT", folded when drawn
ok() { msgs+=("$G $(plain "$sign_ok $*")"); }
fail() { msgs+=("$R $(plain "$sign_bad $*")"); }

# key with a timeout: up, down, left, right, enter, esc, a character, or nothing (timeout). An arrow is
# Esc [ A (or Esc O A); over ssh or mosh its bytes may arrive apart, so wait a bit for the rest.
read_key() {
    local k c1 c2
    # not a timeout (> 128): the terminal is gone, every further read would fail at once
    IFS= read -rsn1 -d '' -t "$1" k || { (( $? > 128 )) && echo || echo q; return 0; }
    case $k in
        $'\e')
            IFS= read -rsn1 -d '' -t 0.3 c1 || { echo esc; return 0; }
            [[ $c1 == '[' || $c1 == O ]] || { echo esc; return 0; }
            IFS= read -rsn1 -d '' -t 0.3 c2 || c2=
            case $c2 in A) echo up ;; B) echo down ;; C) echo right ;; D) echo left ;; *) echo other ;; esac ;;
        $'\n'|$'\r') echo enter ;;
        *) printf '%s\n' "$k" ;;
    esac
}

# root actions through the helper; on failure the reason is in $err
action() {
    local out
    if out=$(h "$1" "$2" 2>&1); then
        # done, but not all of it (the proxy did not start)
        out=${out##*$'\n'}
        [[ $out != nslanes:* ]] || msgs+=("$Y $(plain "$sign_bad $(printable "${out#nslanes: }")")")
        return 0
    fi
    err=${out##*$'\n'}
    err=${err#nslanes: }
    return 1
}

# end_programs TUNNEL – TERM to everything in the tunnel, KILL after 5 s to what is left
end_programs() {
    local t=$1 pids i
    if [[ $(ip netns identify $$ 2>/dev/null) == "$t" ]]; then
        err="this menu runs inside $t itself – start nslanes outside the tunnel to end its programs"
        return 1
    fi
    pids=$(pids_in "$t")
    [[ -n $pids ]] || return 0
    # shellcheck disable=SC2086    # a list of PIDs
    kill -TERM $pids 2>/dev/null || true
    for (( i = 0; i < 50; i++ )); do
        [[ -n $(pids_in "$t") ]] || return 0
        sleep 0.1
    done
    pids=$(pids_in "$t")
    # shellcheck disable=SC2086
    [[ -z $pids ]] || kill -KILL $pids 2>/dev/null || true
    sleep 0.3
    [[ -z $(pids_in "$t") ]] || { err="some programs in $t did not end (other users' programs, or the proxy)"; return 1; }
}

screen() { printf '\e[H%s\e[J' "$1"; }    # redraw without flicker: home, content (lines end with \e[K), clear rest

# add_folded COLOUR TEXT – to out, as many lines as it takes
add_folded() {
    local l
    fold_to $(( cols - 1 )) "$2"
    for l in "${lines[@]}"; do out+="$(paint "$1" "$l")"$'\e[K\n'; done
}

draw_main() {
    local i t s p m c out title=' Tunnels ' bar tw=4 left
    bar=$(printf -- "${box[5]}%.0s" $(seq $(( ${#title} + 2 ))))
    for t in "${tunnels[@]}"; do [[ ${types[$t]} != conflict ]] || tw=8; done
    left=$(( cols - 57 - tw ))    # what the other columns leave for the programs
    (( left > 0 )) || left=0
    out="$(paint $ACC "${box[0]}$bar${box[1]}")"$'\e[K\n'"$(paint $ACC bold "${box[4]} $title ${box[4]}")   $(paint $DIM 'refreshed every 2 s')"$'\e[K\n'
    out+="$(paint $ACC "${box[2]}$bar${box[3]}")"$'\e[K\n'
    out+="$(paint $DIM "     $(pad TUNNEL 12) $(pad TYPE "$tw") $(pad STATE 9) $(pad MODE 11) $(pad PROXY 14) $(cut_to "$left" PROGRAMS)")"$'\e[K\n'
    for i in "${!tunnels[@]}"; do
        t=${tunnels[i]}
        if (( i == sel )); then s="$(paint $ACC bold "$sign_sel")"; else s=' '; fi
        if [[ ${types[$t]} == link ]]; then c=$PORT; else c=$VPN; fi
        s+=" $(pad $(( i + 1 )) 3)$(paint $c "$(pad "$t" 12) $(pad "${types[$t]}" "$tw")") "
        word_of "$t"
        s+="$(paint "$word_colour" "$(pad "$word" 9)")"
        if is_permanent "$t"; then s+=" $(pad permanent 11)"; else s+=" $(pad 'on demand' 11)"; fi
        p=$(proxy_text "$t")
        if [[ $p == "$none" ]]; then s+=" $(paint $DIM "$(pad "$p" 14)")"
        elif [[ $p == *' '@(paused|failed|closing) ]]; then s+=" $(paint $Y "$(pad "$p" 14)")"
        else s+=" $(paint $G "$(pad "$p" 14)")"; fi
        p=$(programs_in "$t")
        if [[ -n $p ]]; then s+=" $(cut_to "$left" "$p")"; else s+=" $(paint $DIM "$(cut_to "$left" "$none")")"; fi
        out+="$s"$'\e[K\n'
    done
    if (( ${#msgs[@]} )); then
        out+=$'\e[K\n'
        for m in "${msgs[@]}"; do add_folded "${m%% *}" "${m#* }"; done
    fi
    out+=$'\e[K\n'"$(paint $DIM "$(cut_to $(( cols - 1 )) "$(plain '↑↓ select · → or Enter actions · r refresh · q quit')")")"$'\e[K\n'
    screen "$out"
}

# tunnel_menu_items TUNNEL – its state and the actions that make sense for it now; sets the variables of tunnel_menu
tunnel_menu_items() {
    local t=$1
    up='' perm='' items=() descs=()
    is_up "$t" && up=1
    is_permanent "$t" && perm=1
    progs=$(programs_in "$t")
    read -r port pst <<<"$(proxy_state "$t")"
    if [[ $port == off ]]; then proxy=off; else proxy="socks5://127.0.0.1:$port ($pst)"; fi
    if [[ -n $up ]]; then
        items+=(stop);         descs+=("take it down – programs in it lose the network$([[ $port == off ]] || echo ', proxy pauses')")
        if [[ -n $progs ]]; then
            items+=(stop+end); descs+=("end the programs in it, then take the tunnel down")
            items+=(end);      descs+=("end the programs in it$([[ -n $perm ]] && echo ', the tunnel stays up' || echo ' – the tunnel then goes down by itself')")
        fi
    else
        items+=(start);        descs+=("bring it up$([[ -n $perm ]] || echo ' – down again once nothing runs in it')$([[ $pst != @(paused|failed) ]] || echo ', proxy too')")
    fi
    if [[ -n $perm ]]; then
        items+=(on-demand);    descs+=("down once nothing runs in it, not started at boot")
    else
        items+=(permanent);    descs+=("permanent: up now and after every boot")
    fi
    if [[ $port == off ]]; then
        items+=(proxy-on);     descs+=("SOCKS5 proxy on 127.0.0.1, for programs outside the tunnel")
    else
        items+=(proxy-off);    descs+=("switch the proxy off – port $port stays for the next time")
    fi
    if [[ ${types[$t]} == link && -n ${shared[$t]:-} ]]; then
        items+=('keep port');  descs+=("only for nslanes, not for NetworkManager (sudo password)")
    elif [[ ${types[$t]} == link ]]; then
        items+=('share port'); descs+=("NetworkManager uses it while no tunnel does (sudo password)")
    fi
    items+=(shell firefox)
    descs+=("a shell in the tunnel – exit it to come back here" "Firefox with the profile $ff_profile, in the background")
}

# draw_tunnel TUNNEL – the screen of tunnel_menu
draw_tunnel() {
    local t=$1 out i s portinfo
    if [[ ${types[$t]} != link ]]; then portinfo=
    elif [[ -n ${shared[$t]:-} ]]; then portinfo=' · port shared with the main network'
    else portinfo=' · port only for nslanes'; fi
    word_of "$t"
    out=" $(paint $ACC bold "$t")"$'\e[K\n'
    add_folded $DIM "$(plain " ${types[$t]} · $word · $([[ -n $perm ]] && echo permanent || echo 'on demand') · programs: ${progs:-none} · proxy: $proxy$portinfo")"
    if [[ -n $up && -n $health_detail ]]; then
        add_folded "$([[ $word == up ]] && echo $DIM || echo $Y)" "$(plain " health: $health_detail${health_endpoint:+ · endpoint $health_endpoint}")"
    fi
    out+=$'\e[K\n'
    for i in "${!items[@]}"; do
        if (( i == sel )); then s="$(paint $ACC bold "$sign_sel")"; else s=' '; fi
        out+="$s $(pad $(( i + 1 )) 3)$(pad "${items[i]}" 10) $(cut_to $(( cols > 17 ? cols - 17 : 0 )) "$(plain "${descs[i]}")")"$'\e[K\n'
    done
    out+=$'\e[K\n'"$(paint $DIM "$(cut_to $(( cols - 1 )) "$(plain '↑↓ select · Enter or number chooses · ← / Esc / q back')")")"$'\e[K\n'
    screen "$out"
}

# tunnel_menu TUNNEL – choose and run an action; result in msgs
tunnel_menu() {
    local t=$1 sel=0 key up perm progs out i items descs proxy port pst mode
    while :; do
        tunnel_menu_items "$t"
        (( sel < ${#items[@]} )) || sel=$(( ${#items[@]} - 1 ))
        draw_tunnel "$t"
        key=$(read_key 2)
        case $key in
            q|esc|left|h|b|$'\x04') return 0 ;;
            up|k) sel=$(( (sel - 1 + ${#items[@]}) % ${#items[@]} )); continue ;;
            down|j) sel=$(( (sel + 1) % ${#items[@]} )); continue ;;
            [1-9]) (( key <= ${#items[@]} )) || continue; sel=$(( key - 1 )) ;;
            enter) ;;
            *) continue ;;
        esac
        err=
        case ${items[sel]} in
            start)     action start "$t" && ok "$t is up" || fail "$t: $err" ;;
            stop)      action stop "$t" && ok "$t is down" || fail "$t: $err" ;;
            stop+end)  if end_programs "$t" && action stop "$t"; then ok "programs in $t ended, $t is down"
                       else fail "$t: $err"; fi ;;
            end)       end_programs "$t" && ok "programs in $t ended" || fail "$t: $err" ;;
            permanent) action enable "$t" && ok "$t is permanent: up now and after every boot" || fail "$t: $err" ;;
            on-demand) action disable "$t" && ok "$t is on demand: down once nothing runs in it" || fail "$t: $err" ;;
            proxy-on)  action proxy-on "$t" && ok "proxy for $t: socks5://127.0.0.1:$(proxy_port "$t")" || fail "$t: $err" ;;
            proxy-off) action proxy-off "$t" && ok "proxy for $t is off" || fail "$t: $err" ;;
            shell)
                stty "$tty_saved"; printf '\e[H\e[2J\e[?25h'
                echo "Shell in the tunnel $t – exit returns to the menu."
                "$self" "$t" || true
                stty -echo -icanon; printf '\e[?25l\e[H\e[2J'
                ;;
            firefox)
                setsid -f "$self" "$t" firefox </dev/null >/dev/null 2>&1 && ok "Firefox is starting in $t" || fail "Firefox did not start"
                ;;
            'share port'|'keep port')
                # an administrator decides: sudo with a password (its prompt and complaints on the terminal)
                mode=${items[sel]% port}
                stty "$tty_saved"; printf '\e[H\e[2J\e[?25h'
                echo "nslanes --port $t $mode – sudo may ask for your password."
                if ! sudo -v; then
                    fail "$t: sudo refused – an administrator decides who has the port (nslanes --port $t $mode)"
                elif out=$(sudo -n "$helper" port "$t" "$mode" 2>&1); then
                    while IFS= read -r i; do ok "$i"; done <<<"$out"
                else
                    fail "$t: $(sed -n '$s/^nslanes: //p' <<<"$out")"
                fi
                load_tunnels
                stty -echo -icanon; printf '\e[?25l\e[H\e[2J'
                ;;
        esac
        return 0
    done
}

menu() {
    local key sel=0
    load_tunnels
    term_width
    (( ${#tunnels[@]} )) || die "no tunnels in /etc/nslanes/tunnels"
    msgs=()
    tty_saved=$(stty -g)
    trap 'stty "$tty_saved"; printf "\e[?25h"' EXIT
    trap 'term_width; printf "\e[H\e[2J"' WINCH
    stty -echo -icanon
    printf '\e[?25l\e[H\e[2J'
    while :; do
        draw_main
        key=$(read_key 2)
        [[ -z $key ]] && continue          # timeout: refresh, messages stay
        msgs=()
        case $key in
            q|esc|$'\x04') break ;;
            up|k) sel=$(( (sel - 1 + ${#tunnels[@]}) % ${#tunnels[@]} )) ;;
            down|j) sel=$(( (sel + 1) % ${#tunnels[@]} )) ;;
            [1-9]) (( key > ${#tunnels[@]} )) || sel=$(( key - 1 )) ;;
            r) load_tunnels; (( sel < ${#tunnels[@]} )) || sel=0 ;;
            enter|right|l) tunnel_menu "${tunnels[sel]}"; printf '\e[H\e[2J' ;;
        esac
    done
    printf '\e[H\e[2J'
}

