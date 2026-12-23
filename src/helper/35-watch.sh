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
declare -A p_conf=() p_keep=() p_hs=() p_ep=() p_rx=() p_rx0=() p_state=() p_probed=() p_asked=() p_lookups=() p_next=() p_said=() p_grace=()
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
    if [[ $cur == '(none'* ]]; then warn "$name: endpoint $host: $new"
    else warn "$name: $why – endpoint $host: $cur → $new"; fi
}

duration() { if (( $1 < 120 )); then echo "$1 s"; elif (( $1 < 7200 )); then echo "$(( $1 / 60 )) min"; else echo "$(( $1 / 3600 )) h"; fi; }

# The state of the watcher. All times are uptime (w_now), 0 = not set; only handshakes are wall-clock time.
w_now=0 w_start=0       # this look, the first one
w_hold=0                # until then nothing is judged stale after a suspend: the network takes a while to come back
w_clock_hold=0          # until then the ages of handshakes count for nothing: the clock was set
w_clock=''              # wall clock minus uptime at the last look: it jumps when the clock is set
w_fast=''               # something is expected within seconds: look again after 2 s, not 30
lookup_waits=(60 120 300 600 900)    # between two lookups of an endpoint's name

wg_in() { nsenter --net="/run/netns/$1" -- "${@:2}"; }    # wg_in TUNNEL COMMAND… – in its namespace

# wg_clocks PAUSE LAST – what a suspend or a clock that was set means for what is on its way (LAST: the look before)
wg_clocks() {
    local key clock=$(( EPOCHSECONDS - w_now )) jumped=''
    if (( w_now - $2 > $1 + 15 )); then
        jumped=1 w_hold=$(( w_now + 45 ))
    fi
    # a probe is no help while the session lasts (no new handshake): nothing is judged until it is over (180 s)
    if [[ -n $w_clock ]] && (( clock - w_clock > 10 || w_clock - clock > 10 )); then
        jumped=1 w_clock_hold=$(( w_now + 200 ))
    fi
    w_clock=$clock
    [[ -z $jumped ]] || for key in "${p_keys[@]}"; do p_asked[$key]=0; done
}

# wg_read_peers TUNNEL – p_hs, p_ep, p_rx from the kernel
wg_read_peers() {
    local a b what=''
    # shellcheck disable=SC2016    # expanded by sh
    while read -r a b _; do
        case $a in
            @*) what=$a; continue ;;
        esac
        case $what in
            @latest-handshakes) p_hs[$a]=$b ;;
            @endpoints)         p_ep[$a]=$b ;;
            @transfer)          p_rx[$a]=$b ;;
        esac
    done < <(wg_in "$1" sh -c '
        for w in latest-handshakes endpoints transfer; do echo "@$w"; wg show "$0" "$w"; done' "wg-$1" 2>/dev/null)
}

# wg_age KEY – sets age to the seconds since the last handshake (-1: none yet) and limit to how old it may be
wg_age() {
    limit=180
    (( ! ${p_keep[$1]} )) || limit=$(( 195 + ${p_keep[$1]} ))
    age=-1
    (( ${p_hs[$1]:-0} )) || return 0
    age=$(( EPOCHSECONDS - ${p_hs[$1]} ))
    # in the future: the clock was set back, the age is unknown
    if (( age < -5 )); then age=$(( limit + 1 )); elif (( age < 0 )); then age=0; fi
}

# wg_judge TUNNEL KEY – the peer's state after this look. It uses age and limit of wg_age.
wg_judge() {
    local name=$1 key=$2
    if (( age >= 0 && age <= limit )) ||
        [[ -n ${p_rx0[$key]:-} && ${p_rx[$key]:-0} -gt ${p_rx0[$key]:-0} ]]; then
        [[ ${p_state[$key]} != stale || -z ${p_said[$key]:-} ]] || warn "$name: the server answers again"
        p_state[$key]=ok p_asked[$key]=0 p_lookups[$key]=0 p_next[$key]=0 p_said[$key]='' p_grace[$key]=0
    elif ! has_route "$(ep_addr "${p_ep[$key]:-}")"; then
        # no network is not a dead server: no probe, no DNS
        p_state[$key]=offline p_asked[$key]=0 p_probed[$key]=0 p_grace[$key]=0
        if ! has_default_route; then
            :
        elif [[ ${p_ep[$key]:-} == '(none)' ]]; then
            # never resolved: the tunnel came up before the network. At every look, often in the first two minutes
            ! wg_reresolve "$name" "$key" '' || w_fast=1
            (( w_now - w_start >= 120 )) || w_fast=1
        # there is a network, only without the address family of this endpoint: the name may have another
        elif wg_lookup_due "$key"; then
            ! wg_reresolve "$name" "$key" '' || w_fast=1
        fi
    elif (( w_now < w_clock_hold )); then
        :
    elif [[ ${p_state[$key]} == offline ]]; then
        # the network is back: the server gets the time to answer
        p_state[$key]=starting p_grace[$key]=$w_now w_fast=1
        (( ${p_keep[$key]} )) || { wg_probe "$name" "$key"; p_asked[$key]=$w_now; }
    elif (( ${p_keep[$key]} )); then
        wg_judge_kept "$key"
    else
        wg_judge_probed "$name" "$key"
    fi
}

# a silent peer with PersistentKeepalive: the kernel asks by itself, so only the time counts
wg_judge_kept() {
    local key=$1
    if (( w_now < w_hold )); then
        w_fast=1
    elif (( ! ${p_grace[$key]} )) && [[ ${p_state[$key]} == ok ]]; then
        # perhaps the network was away between two looks: the kernel's next keepalive tells
        p_grace[$key]=$w_now w_fast=1
    elif (( ${p_grace[$key]} && w_now - ${p_grace[$key]} < ${p_keep[$key]} + 20 )); then
        w_fast=1
    elif (( age < 0 && w_now - w_start < 20 )); then
        p_state[$key]=starting
    else
        p_state[$key]=stale
    fi
}

# a silent peer without it: asked with a probe, at once, every minute while it is stale, every 5 minutes otherwise
wg_judge_probed() {
    local name=$1 key=$2
    if (( ${p_asked[$key]} )); then
        # 20 s for the first handshake, 15 s for an answer to a later probe
        (( w_now - ${p_asked[$key]} < (age < 0 ? 20 : 15) || w_now < w_hold )) || p_state[$key]=stale p_asked[$key]=0
    elif [[ ${p_state[$key]} == stale ]]; then
        (( w_now - ${p_probed[$key]} < 60 )) || { wg_probe "$name" "$key"; p_probed[$key]=$w_now; w_fast=1; }
    elif (( ! ${p_probed[$key]} || w_now - ${p_probed[$key]} >= 300 )); then
        wg_probe "$name" "$key"
        p_asked[$key]=$w_now
        # the probe at start does not count for the 5 minutes between two of them
        (( age < 0 )) || p_probed[$key]=$w_now
    fi
}

# wg_lookup_due KEY – whether the name of the endpoint may be looked up now; if so, the next time is set
wg_lookup_due() {
    local n=${p_lookups[$1]}
    (( w_now >= ${p_next[$1]} && w_now >= w_hold )) || return 1
    p_next[$1]=$(( w_now + lookup_waits[n < 4 ? n : 4] )) p_lookups[$1]=$(( n + 1 ))
}

# wg_look TUNNEL – one look at every peer
wg_look() {
    local name=$1 key age limit
    wg_read_peers "$name"
    w_fast=''
    for key in "${p_keys[@]}"; do
        wg_age "$key"
        wg_judge "$name" "$key"
        p_rx0[$key]=${p_rx[$key]:-0}
        if [[ ${p_state[$key]} == stale ]] && wg_lookup_due "$key" &&
            wg_reresolve "$name" "$key" "$(duration $(( age < 0 ? w_now - w_start : age )))"; then
            # WireGuard shakes hands only when there is something to send
            (( ${p_keep[$key]} )) || { wg_probe "$name" "$key"; p_probed[$key]=$w_now; }
            w_fast=1
        fi
        # an answer comes within seconds: look often until then
        (( ! ${p_asked[$key]} && ( ${p_probed[$key]} == 0 || w_now - ${p_probed[$key]} > 16 ) )) || w_fast=1
    done
}

# wg_worst – sets worst to the index of the peer that does worst: the health file shows this one
wg_worst() {
    local i r rank=9
    for i in "${!p_keys[@]}"; do
        case ${p_state[${p_keys[i]}]} in stale) r=0 ;; offline) r=1 ;; starting) r=2 ;; *) r=3 ;; esac
        (( r >= rank )) || worst=$i rank=$r
    done
}

# wg_detail STATE HANDSHAKE ENDPOINT – the state in words
wg_detail() {
    local ago
    ago=$(duration $(( EPOCHSECONDS > $2 ? EPOCHSECONDS - $2 : 0 )))
    case $1 in
        ok)       echo "handshake $ago ago" ;;
        starting) if (( $2 )); then echo "waiting for an answer from the server"
                  else echo "waiting for the first handshake"; fi ;;
        offline)  if [[ $3 == '(none)' ]] && has_default_route; then echo "the name of the server cannot be resolved"
                  else echo "no network"; fi ;;
        stale)    if (( $2 )); then echo "no answer from the server for $ago"
                  else echo "no handshake since start – the server does not answer, or the keys do not match"; fi ;;
    esac
}

watch_wg() {
    local name=$1 key last pause=2 worst handshake detail shown='' written=0
    wg_peers "$conf_dir/$name.conf"
    if (( ! ${#p_keys[@]} )); then
        while :; do health_write "$name" ok "no peer with an endpoint – nothing to check"; watch_sleep 30; done
    fi
    for key in "${p_keys[@]}"; do
        p_state[$key]=starting p_asked[$key]=0 p_probed[$key]=0 p_lookups[$key]=0 p_next[$key]=0 p_grace[$key]=0
    done
    uptime_now
    w_start=$up_now last=$up_now
    while :; do
        uptime_now
        w_now=$up_now
        wg_clocks "$pause" "$last"
        last=$w_now
        wg_look "$name"

        wg_worst
        key=${p_keys[worst]} handshake=${p_hs[${p_keys[worst]}]:-0}
        if [[ "${p_state[$key]} $handshake" != "$shown" ]] || (( w_now - written >= 28 )); then
            detail=$(wg_detail "${p_state[$key]}" "$handshake" "${p_ep[$key]:-}")
            (( ${#p_keys[@]} < 2 )) || detail="peer $(( worst + 1 )) of ${#p_keys[@]}, $(ep_addr "${p_conf[$key]}"): $detail"
            health_write "$name" "${p_state[$key]}" "$detail" "${handshake#0}" "${p_ep[$key]:-}"
            shown="${p_state[$key]} $handshake" written=$w_now
        fi
        if [[ -n $w_fast ]] || (( w_now - w_start < 22 )); then pause=2; else pause=30; fi
        watch_sleep "$pause"
    done
}

