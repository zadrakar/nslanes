# tunnel_watch TUNNEL TYPE – after "ready", the main process of the unit of a WireGuard tunnel or a static network
# port watches it. An error in here must never take a working tunnel down: whatever happens, it ends with 0, and the
# unit stays active (exited).
sleeper=
tunnel_watch() {
    set +eu
    trap 'exit 0' EXIT
    trap '[[ -z $sleeper ]] || kill "$sleeper" 2>/dev/null; exit 0' TERM INT HUP
    case $2 in
        wg)   watch_wg "$1" ;;
        link) watch_port "$1" "$link_dev" ;;
    esac
    exit 0
}
# a sleep that a signal ends at once (bash runs a trap only after a command in the foreground has ended)
watch_sleep() { sleep "$1" & sleeper=$!; wait "$sleeper"; sleeper=; }

watch_port() {
    local name=$1 dev=$2 line
    while :; do
        line=$(ip -n "$name" -o link show dev "$dev" 2>/dev/null)
        if [[ -z $line ]]; then health_write "$name" nocable "$dev is gone (unplugged?) – stop and start the tunnel"
        elif [[ $line == *LOWER_UP* ]]; then health_write "$name" ok "cable connected on $dev"
        else health_write "$name" nocable "no cable on $dev"; fi
        watch_sleep 10
    done
}

# watch_wg TUNNEL – an idle WireGuard tunnel sends nothing, so it looks the same as one whose server is gone. The
# watcher probes it: switching a peer's persistent-keepalive from off to on makes the kernel send an empty packet at
# once, and without a valid session (180 s) a handshake first. A peer whose configuration has PersistentKeepalive is
# never probed (that would switch it off): the kernel does the same by itself.
# When a peer does not answer and its Endpoint is a name, the name is resolved again (in the main network: DNS in the
# tunnel would need the tunnel) and the peer gets the next address: a provider may have moved it.
# shellcheck disable=SC2034    # p_* are read through the loops
declare -A p_conf=() p_keep=() p_hs=() p_ep=() p_rx=() p_rx0=() p_state=() p_probe=() p_wait=() p_tries=() p_next=() p_said=() p_grace=()
p_keys=()
# peers of the configuration, in its order: the keys, Endpoint and PersistentKeepalive
wg_peers() {
    local line k v key='' ep='' ka=0
    wg_peer_end() { [[ -z $key || -z $ep ]] || { p_keys+=("$key"); p_conf[$key]=$ep; p_keep[$key]=$ka; }; key='' ep='' ka=0; }
    while IFS= read -r line; do
        if [[ $line =~ ^[[:space:]]*\[ ]]; then wg_peer_end; continue; fi
        [[ $line == *=* ]] || continue
        k=${line%%=*} v=${line#*=}
        k=${k//[[:space:]]/} v=${v%%#*} v=${v//[[:space:]]/}
        case ${k,,} in
            publickey)           key=$v ;;
            endpoint)            ep=$v ;;
            persistentkeepalive) [[ ! $v =~ ^[0-9]+$ ]] || ka=$(( 10#$v )) ;;
        esac
    done < <(wg-quick strip "$1" 2>/dev/null | grep -vi '^[[:space:]]*\(PrivateKey\|PresharedKey\)')
    wg_peer_end
}
# "ADDR:PORT" or "[ADDR]:PORT" → the address
ep_addr() { local a=${1%:*}; a=${a#[}; echo "${a%]}"; }

wg_probe() {    # wg_probe TUNNEL KEY
    nsenter --net="/run/netns/$1" -- wg set "wg-$1" peer "$2" persistent-keepalive 25 &&
        nsenter --net="/run/netns/$1" -- wg set "wg-$1" peer "$2" persistent-keepalive 0
}

# wg_reresolve TUNNEL KEY SILENCE – status 0 when the peer got another address. SILENCE: how long the server has not
# answered; empty when only the present address has no route here (then only a change is worth a line)
wg_reresolve() {
    local name=$1 key=$2 silence=$3 host port cur a i why new='' all=() ok=()
    host=$(ep_addr "${p_conf[$key]}") port=${p_conf[$key]##*:}
    [[ ! $host =~ ^[0-9.]+$ && $host != *:* ]] || return 1    # an address: nothing to resolve
    cur=$(ep_addr "${p_ep[$key]}")
    mapfile -t all < <(timeout 10 getent ahosts "$host" | awk '$2 == "STREAM" && $1 !~ /%/ && !seen[$1]++ { print $1 }')
    # only addresses of a family the main network has a route for
    for a in "${all[@]}"; do ! has_route "$a" || ok+=("$a"); done
    if (( ${#ok[@]} )); then
        # the next one after the present address; its order changes from one lookup to the next
        mapfile -t all < <(printf '%s\n' "${ok[@]}" | sort)
        for i in "${!all[@]}"; do
            [[ ${all[i]} != "$cur" ]] || new=${all[$(( (i + 1) % ${#all[@]} ))]}
        done
        new=${new:-${ok[0]}}
    fi
    if [[ -z $new || $new == "$cur" ]]; then
        if [[ -n $silence && -z ${p_said[$key]:-} ]]; then
            if [[ -z $new ]]; then warn "$name: no answer for $silence – $host cannot be resolved"
            else warn "$name: no answer for $silence – endpoint unchanged ($host: $cur), the server does not answer"; fi
            p_said[$key]=1
        fi
        return 1
    fi
    a=$new; [[ $a != *:* ]] || a="[$a]"
    if [[ -n $silence ]]; then why="no answer for $silence"; else why="no route to the server"; fi
    nsenter --net="/run/netns/$name" -- wg set "wg-$name" peer "$key" endpoint "$a:$port" || return 1
    warn "$name: $why – endpoint $host: $cur → $new"
}

duration() { if (( $1 < 120 )); then echo "$1 s"; elif (( $1 < 7200 )); then echo "$(( $1 / 60 )) min"; else echo "$(( $1 / 3600 )) h"; fi; }

watch_wg() {
    # everything is measured in uptime; only handshakes come in wall-clock time, which can be set meanwhile
    local name=$1 iface=wg-$1 start now last pause=2 fast written=0 shown='' offset='' grace=0 settle=0
    local key what a b c age wall limit silence i worst rank r state detail waits=(60 120 300 600 900)
    uptime_now; start=$up_now last=$up_now
    wg_peers "$conf_dir/$name.conf"
    if (( ! ${#p_keys[@]} )); then
        while :; do health_write "$name" ok "no peer with an endpoint – nothing to check"; watch_sleep 30; done
    fi
    for key in "${p_keys[@]}"; do p_state[$key]=starting p_wait[$key]=0 p_probe[$key]=0 p_tries[$key]=0 p_next[$key]=0 p_grace[$key]=0; done
    while :; do
        uptime_now; now=$up_now
        # suspended meanwhile: a probe on its way counts no more, and nothing is judged for a while
        if (( now - last > pause + 15 )); then
            for key in "${p_keys[@]}"; do p_wait[$key]=0; done
            settle=$(( now + 45 ))    # Wi-Fi and the like take a while to come back
        fi
        # the clock was set: the ages of the handshakes are wrong. The probe is no help while the session lasts (no new
        # handshake), so nothing is judged until it is over (180 s)
        a=$(( EPOCHSECONDS - now ))
        if [[ -n $offset ]] && (( a - offset > 10 || offset - a > 10 )); then
            grace=$(( now + 200 ))
            for key in "${p_keys[@]}"; do p_wait[$key]=0; done
        fi
        offset=$a
        last=$now
        what=
        # shellcheck disable=SC2016    # expanded by sh
        while read -r a b c; do
            case $a in
                @*) what=$a ;;
                *)  case $what in
                        @latest-handshakes) p_hs[$a]=$b ;;
                        @endpoints)         p_ep[$a]=$b ;;
                        @transfer)          p_rx[$a]=$b ;;
                    esac ;;
            esac
        done < <(nsenter --net="/run/netns/$name" -- sh -c '
            for w in latest-handshakes endpoints transfer; do echo "@$w"; wg show "$0" "$w"; done' "$iface" 2>/dev/null)
        fast=0
        for key in "${p_keys[@]}"; do
            limit=180
            (( ! ${p_keep[$key]} )) || limit=$(( 195 + ${p_keep[$key]} ))
            if (( ! ${p_hs[$key]:-0} )); then
                age=-1    # none yet
            else
                age=$(( EPOCHSECONDS - ${p_hs[$key]} ))
                # in the future: the clock was set back, the age is unknown
                if (( age < -5 )); then age=$(( limit + 1 )); elif (( age < 0 )); then age=0; fi
            fi
            if (( age >= 0 && age <= limit )) ||
                [[ -n ${p_rx0[$key]:-} && ${p_rx[$key]:-0} -gt ${p_rx0[$key]:-0} ]]; then
                [[ ${p_state[$key]} != stale || -z ${p_said[$key]:-} ]] || warn "$name: the server answers again"
                p_state[$key]=ok p_wait[$key]=0 p_tries[$key]=0 p_next[$key]=0 p_said[$key]='' p_grace[$key]=0
            elif ! has_route "$(ep_addr "${p_ep[$key]:-}")"; then
                # no network is not a dead server: no probe, no DNS
                p_state[$key]=offline p_wait[$key]=0 p_probe[$key]=0 p_grace[$key]=0
                # … unless there is a network, only without the address family of this endpoint: the name may have another
                if (( now >= ${p_next[$key]} && now >= settle )) && has_default_route; then
                    i=${p_tries[$key]}
                    p_next[$key]=$(( now + waits[i < 4 ? i : 4] )) p_tries[$key]=$(( i + 1 ))
                    ! wg_reresolve "$name" "$key" '' || fast=1
                fi
            elif (( now < grace )); then
                :
            elif [[ ${p_state[$key]} == offline ]]; then
                # the network is back: the server gets the time to answer
                p_state[$key]=starting p_grace[$key]=$now fast=1
                (( ${p_keep[$key]} )) || { wg_probe "$name" "$key"; p_wait[$key]=$now; }
            elif (( ${p_keep[$key]} && now < settle )); then
                fast=1
            elif (( ${p_keep[$key]} && ! ${p_grace[$key]} )) && [[ ${p_state[$key]} == ok ]]; then
                # perhaps the network was away between two looks: the kernel's next keepalive tells
                p_grace[$key]=$now fast=1
            elif (( ${p_keep[$key]} && ${p_grace[$key]} && now - ${p_grace[$key]} < ${p_keep[$key]} + 20 )); then
                fast=1
            elif (( ${p_keep[$key]} )); then
                if (( age < 0 && now - start < 20 )); then p_state[$key]=starting; else p_state[$key]=stale; fi
            elif (( ${p_wait[$key]} )); then
                # 20 s for the first handshake, 15 s for an answer to a later probe
                (( now - ${p_wait[$key]} < (age < 0 ? 20 : 15) || now < settle )) || p_state[$key]=stale p_wait[$key]=0
            elif [[ ${p_state[$key]} == stale ]]; then
                (( now - ${p_probe[$key]} < 60 )) || { wg_probe "$name" "$key"; p_probe[$key]=$now; fast=1; }
            elif (( ! ${p_probe[$key]} || now - ${p_probe[$key]} >= 300 )); then
                wg_probe "$name" "$key"
                p_wait[$key]=$now
                # the probe at start does not count for the 5 minutes between two of them
                (( age < 0 )) || p_probe[$key]=$now
            fi
            p_rx0[$key]=${p_rx[$key]:-0}
            if [[ ${p_state[$key]} == stale ]] && (( now >= ${p_next[$key]} && now >= settle )); then
                silence=$(duration $(( age < 0 ? now - start : age )))
                i=${p_tries[$key]}
                p_next[$key]=$(( now + waits[i < 4 ? i : 4] )) p_tries[$key]=$(( i + 1 ))
                if wg_reresolve "$name" "$key" "$silence"; then
                    # WireGuard shakes hands only when there is something to send
                    (( ${p_keep[$key]} )) || { wg_probe "$name" "$key"; p_probe[$key]=$now; }
                    fast=1
                fi
            fi
            # an answer comes within seconds: look often until then
            (( ! ${p_wait[$key]} && ( ${p_probe[$key]} == 0 || now - ${p_probe[$key]} > 16 ) )) || fast=1
        done
        # the file shows the peer that does worst
        worst='' rank=9
        for i in "${!p_keys[@]}"; do
            case ${p_state[${p_keys[i]}]} in stale) r=0 ;; offline) r=1 ;; starting) r=2 ;; *) r=3 ;; esac
            (( r >= rank )) || worst=$i rank=$r
        done
        key=${p_keys[worst]} state=${p_state[${p_keys[worst]}]} a=${p_hs[${p_keys[worst]}]:-0}
        wall=$(( EPOCHSECONDS > a ? EPOCHSECONDS - a : 0 ))    # how long ago
        case $state in
            ok)       detail="handshake $(duration $wall) ago" ;;
            starting) if (( a )); then detail="waiting for an answer from the server"
                      else detail="waiting for the first handshake"; fi ;;
            offline)  detail="no network" ;;
            stale)    if (( a )); then detail="no answer from the server for $(duration $wall)"
                      else detail="no handshake since start – the server does not answer, or the keys do not match"; fi ;;
        esac
        (( ${#p_keys[@]} < 2 )) || detail="peer $(( worst + 1 )) of ${#p_keys[@]}, $(ep_addr "${p_conf[$key]}"): $detail"
        if [[ "$state $a" != "$shown" ]] || (( now - written >= 28 )); then
            health_write "$name" "$state" "$detail" "${a#0}" "${p_ep[$key]:-}"
            shown="$state $a" written=$now
        fi
        if (( fast || now - start < 22 )); then pause=2; else pause=30; fi
        watch_sleep "$pause"
    done
}

