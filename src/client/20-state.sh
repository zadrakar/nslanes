# --- state of the tunnels ------------------------------------------------------------------------------------
# load_tunnels asks the helper which tunnels there are (sudo, which logs every call: only when something changed),
# load_state how they do, in one go for all of them. The menu draws from these variables only.
tunnels=()                # the names, VPN tunnels first, then network ports
declare -A types=()       # wg, ovpn, link, conflict (several files of one name: refused)
declare -A shared=()      # 1: a network port the main network uses while the tunnel is down
unused=()                 # configurations with a name nslanes cannot use
tunnels_seen=''           # the directory's time when they were read

declare -A st_unit=()     # systemd's word: active, activating, deactivating, failed, inactive
declare -A st_word=()     # STATE, for people
declare -A st_level=()    # how it is: good, warn, bad, off
declare -A st_detail=()   # more about it, one line
declare -A st_mode=()     # on demand, by hand, permanent
declare -A st_port=()     # the port of its proxy when it is on, else empty
declare -A st_proxy=()    # what the proxy does: listening, in use, no tunnel, paused, failed
declare -A st_progs=()    # your programs in it: "firefox, curl"

conf_dir=/etc/nslanes/tunnels
run_dir=/run/nslanes

load_tunnels() {
    local name type share list ports=()
    check_helper
    tunnels_seen=$(tunnels_changed)
    list=$(h list) || die "the list of the tunnels cannot be read"
    tunnels=() types=() shared=() unused=()
    while read -r name type share; do
        [[ -n $name ]] || continue
        if [[ $name == '!' ]]; then unused+=("$(printable "$type${share:+ $share}")"); continue; fi
        types[$name]=$type
        [[ $share != share ]] || shared[$name]=1
        if [[ $type == link ]]; then ports+=("$name"); else tunnels+=("$name"); fi
    done <<<"$list"
    tunnels+=("${ports[@]}")
}
tunnels_changed() { stat -c '%y %i' "$conf_dir" 2>/dev/null || true; }
no_tunnels="there are no tunnels yet. Copy a configuration from your VPN provider: \
sudo install -m 600 FILE.conf $conf_dir/NAME.conf (OpenVPN: NAME.ovpn) – NAME: at most 12 characters, a-z 0-9 -"
# need_tunnel NAME – ends nslanes when there is none of this name; loads the tunnels
need_tunnel() {
    load_tunnels
    [[ -z ${types[${1:-?}]:-} ]] || return 0
    (( ${#tunnels[@]} )) || die "$no_tunnels"
    die "unknown tunnel '$1' (available: ${tunnels[*]})"
}

load_state() {
    local t key value id='' active='' enabled='' units=()
    local -A u_active=() u_enabled=()
    st_unit=() st_word=() st_level=() st_detail=() st_mode=() st_port=() st_proxy=() st_progs=()
    (( ${#tunnels[@]} )) || return 0
    for t in "${tunnels[@]}"; do
        units+=("nslanes@$t.service")
        # not without a port: systemd would complain in the journal, at every look, about a socket that listens nowhere
        [[ ! -e /etc/systemd/system/nslanes-proxy@$t.socket.d/port.conf ]] || units+=("nslanes-proxy@$t.socket" "nslanes-proxy@$t.service")
    done
    # a block of KEY=value lines per unit, in no fixed order, with an empty line between two
    while IFS='=' read -r key value; do
        case $key in
            Id)            id=$value ;;
            ActiveState)   active=$value ;;
            UnitFileState) enabled=$value ;;
            '')            u_active[${id:-?}]=$active u_enabled[${id:-?}]=$enabled id='' active='' enabled='' ;;
        esac
    done < <(systemctl show -p Id -p ActiveState -p UnitFileState "${units[@]}" 2>/dev/null; echo)
    load_programs
    for t in "${tunnels[@]}"; do
        st_unit[$t]=${u_active[nslanes@$t.service]:-inactive}
        if [[ ${u_enabled[nslanes@$t.service]:-} == enabled ]]; then st_mode[$t]=permanent
        elif [[ ${st_unit[$t]} == active && -e $run_dir/held/$t ]]; then st_mode[$t]='by hand'
        else st_mode[$t]='on demand'; fi
        load_word "$t"
        if [[ ${u_enabled[nslanes-proxy@$t.socket]:-} == enabled ]]; then
            load_proxy "$t" "${u_active[nslanes-proxy@$t.socket]:-}" "${u_active[nslanes-proxy@$t.service]:-}"
        fi
    done
}

# load_word TUNNEL – st_word, st_level and st_detail from the unit's state and the file its main process keeps
load_word() {
    local t=$1 word level=warn detail='' plain
    if [[ ${types[$t]} == conflict ]]; then
        word='2 files' level=bad detail="several files in $conf_dir are called $t – keep one of them"
    else
        case ${st_unit[$t]} in
            active)
                load_health "$t"
                detail=$health_detail${health_endpoint:+ · server $health_endpoint}
                case $health in
                    starting)   word=starting ;;
                    stale)      word='no reply' ;;
                    offline)    word=offline ;;
                    connecting) word=connecting ;;
                    nolease)    word='no lease' ;;
                    nocable)    word='no cable' ;;
                    *)          word=up level=good ;;
                esac ;;
            activating|reloading) word=starting ;;
            deactivating)         word=stopping ;;
            failed)
                word=failed level=bad
                { detail=$(<"$run_dir/health/$t.failed"); } 2>/dev/null ||
                    detail="the reason is not known – sudo journalctl -u nslanes@$t -n 30" ;;
            *)                    word=down level=off ;;
        esac
    fi
    to_plain "$detail"
    st_word[$t]=$word st_level[$t]=$level st_detail[$t]=$plain
}

# load_health TUNNEL – how a running tunnel does, from the file its unit's main process keeps (KEY=value, read, never
# sourced): sets health (ok, starting, stale, offline, connecting, nolease, nocable, or unknown), health_detail and
# health_endpoint. A file nobody has touched for 90 s says nothing any more.
health='' health_detail='' health_endpoint=''
load_health() {
    local file=$run_dir/health/$1 key value handshake='' mtime age
    health=unknown health_detail='' health_endpoint=''
    if ! mtime=$(stat -c %Y -- "$file" 2>/dev/null); then
        health_detail='nothing is known about its health (started by an older nslanes?) – stop and start it'
        return 0
    fi
    if (( EPOCHSECONDS - mtime > 90 )); then
        health_detail='nothing watches its health any more – stop and start it'
        return 0
    fi
    while IFS='=' read -r key value; do
        case $key in
            state)     health=$value ;;
            detail)    health_detail=$value ;;
            endpoint)  health_endpoint=$value ;;
            handshake) handshake=$value ;;
        esac
    done 2>/dev/null <"$file" || true    # gone since: the tunnel went down
    # the file is written every 30 s: the age as it is now
    if [[ $health == ok && $handshake =~ ^[0-9]+$ && $health_detail =~ ^(.*)handshake\ .*\ ago$ ]]; then
        age=$(( EPOCHSECONDS - handshake ))
        if (( age < 120 )); then age="$age s"; else age="$(( age / 60 )) min"; fi
        health_detail="${BASH_REMATCH[1]}handshake $age ago"
    fi
}

# load_proxy TUNNEL SOCKET SERVICE – st_port and st_proxy of a proxy that is on, from the states of its units
load_proxy() {
    local t=$1 pid
    st_port[$t]=$(proxy_port "$t")
    [[ -n ${st_port[$t]} ]] || return 0
    if [[ -e $run_dir/paused/$t ]]; then
        st_proxy[$t]=paused    # stopped with the tunnel until start or reboot: connections are closed
    elif [[ $3 == active ]]; then
        # when the tunnel cannot come up the proxy only closes connections (its target is the non-existent no-tunnel.sock)
        pid=$(systemctl show -P MainPID "nslanes-proxy@$t.service")
        if [[ $( { tr '\0' ' ' <"/proc/$pid/cmdline"; } 2>/dev/null) == *no-tunnel.sock* ]]; then st_proxy[$t]='no tunnel'
        else st_proxy[$t]='in use'; fi
    elif [[ $2 == active ]]; then
        st_proxy[$t]=listening
    else
        st_proxy[$t]=failed
    fi
}
proxy_port() {
    local line file=/etc/systemd/system/nslanes-proxy@$1.socket.d/port.conf
    [[ -r $file ]] || return 0
    while IFS= read -r line; do
        [[ ! $line =~ ^ListenStream=127\.0\.0\.1:([0-9]+)$ ]] || { echo "${BASH_REMATCH[1]}"; return 0; }
    done <"$file"
}

# load_programs – st_progs: the programs started in the tunnels without their child processes (Firefox = one name, not
# twenty), each name once. Only yours: other users' processes cannot be looked into.
load_programs() {
    local t inode link path pid ppid stat comm
    local -A by_inode=() in_ns=()
    while read -r inode path; do by_inode[$inode]=${path##*/}; done < <(stat -L -c '%i %n' /run/netns/* 2>/dev/null)
    while read -r link path; do
        inode=${link//[!0-9]/}
        t=${by_inode[${inode:-0}]:-}
        [[ -n $t && -n ${types[$t]:-} ]] || continue
        path=${path%/ns/net}
        in_ns[${path#/proc/}]=$t
    done < <(find /proc/[0-9]*/ns/net -maxdepth 0 -printf '%l %p\n' 2>/dev/null)
    for pid in "${!in_ns[@]}"; do
        t=${in_ns[$pid]}
        { stat=$(<"/proc/$pid/stat") && comm=$(<"/proc/$pid/comm"); } 2>/dev/null || continue
        read -r _ ppid _ <<<"${stat##*) }"
        [[ ${in_ns[$ppid]:-} != "$t" ]] || continue
        comm=${comm//[![:print:]]/?}    # a program chooses its name itself
        [[ ", ${st_progs[$t]:-}, " == *", $comm, "* ]] || st_progs[$t]=${st_progs[$t]:+${st_progs[$t]}, }$comm
    done
}
# pids_in TUNNEL – all processes in it that you may look into
pids_in() { ip netns pids "$1" 2>/dev/null || true; }

type_word() { case ${types[$1]} in link) echo port ;; conflict) echo '?' ;; *) echo "${types[$1]}" ;; esac; }
# proxy_text TUNNEL – sets proxy: none, :1081, ":1081 in use" …
proxy_text() {
    proxy=$none
    [[ -n ${st_port[$1]:-} ]] || return 0
    proxy=":${st_port[$1]}"
    [[ ${st_proxy[$1]} == listening ]] || proxy+=" ${st_proxy[$1]}"
}
unused_text() { echo "$conf_dir/$1 is not used: the name of a tunnel has at most 12 characters, a-z 0-9 -"; }

# the overview: nslanes --status, or nslanes without a terminal
overview() {
    local t proxy file
    load_tunnels
    (( ${#tunnels[@]} + ${#unused[@]} )) || { echo "nslanes: $no_tunnels" >&2; return 0; }
    load_state
    {
        printf 'TUNNEL\tTYPE\tSTATE\tMODE\tPROXY\tPROGRAMS\n'
        for t in "${tunnels[@]}"; do
            proxy_text "$t"
            printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$t" "$(type_word "$t")" "${st_word[$t]}" "${st_mode[$t]}" "$proxy" "${st_progs[$t]:-$none}"
        done
    } | column -t -s $'\t'
    for file in "${unused[@]}"; do echo "nslanes: $(unused_text "$file")" >&2; done
}
