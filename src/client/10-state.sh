# --- state of the tunnels ------------------------------------------------------------------------------------
# The helper lists "NAME TYPE" (wg, ovpn, link; conflict = several files, refused), "NAME link share" for a shared
# network port; an older one only the names
list_tunnels() { h list | cut -d' ' -f1; }
# load_tunnels – tunnels=(NAME…), VPN tunnels first, then network ports; types[NAME]=TYPE, shared[NAME]=1 for a
# shared port; in the current shell
tunnels=()
declare -A types=() shared=()
load_tunnels() {
    local n t sh ports=()
    check_helper
    tunnels=() types=() shared=()
    while read -r n t sh; do
        types[$n]=${t:-wg}
        [[ $sh != share ]] || shared[$n]=1
        if [[ $t == link ]]; then ports+=("$n"); else tunnels+=("$n"); fi
    done < <(h list)
    tunnels+=("${ports[@]}")
}
is_up() { systemctl -q is-active "nslanes@$1"; }
# failed: the last start failed, or the tunnel ended on its own (OpenVPN exited); start tries again
is_failed() { systemctl -q is-failed "nslanes@$1"; }
# health_of TUNNEL – how a running tunnel does, from the file its unit's main process keeps (KEY=value, read, never
# sourced): sets health (ok, starting, stale, offline, connecting, nolease, nocable, or unknown), health_detail and
# health_endpoint. A file nobody has touched for 90 s says nothing any more.
health='' health_detail='' health_endpoint=''
health_of() {
    local f=/run/nslanes/health/$1 key value hs='' mtime age
    health=unknown health_detail='' health_endpoint=''
    if ! mtime=$(stat -c %Y -- "$f" 2>/dev/null); then
        health_detail=$(plain 'no health data – started by an older nslanes, restart the tunnel')
        return 0
    fi
    if (( EPOCHSECONDS - mtime > 90 )); then
        health_detail=$(plain 'no health data – nothing watches the tunnel any more, restart it')
        return 0
    fi
    while IFS='=' read -r key value; do
        value=$(printable "$(plain "$value")")
        case $key in
            state)     health=$value ;;
            detail)    health_detail=$value ;;
            endpoint)  health_endpoint=$value ;;
            handshake) hs=$value ;;
        esac
    done 2>/dev/null <"$f" || true    # gone since: the tunnel went down
    # the file is written every 30 s: the age as it is now
    if [[ $health == ok && $hs =~ ^[0-9]+$ && $health_detail =~ ^(.*)handshake\ .*\ ago$ ]]; then
        age=$(( EPOCHSECONDS - hs ))
        if (( age < 120 )); then age="$age s"; else age="$(( age / 60 )) min"; fi
        health_detail="${BASH_REMATCH[1]}handshake $age ago"
    fi
}
# word_of TUNNEL – its state for people: sets word and word_colour (up, or what is wrong with a running tunnel)
word='' word_colour=''
word_of() {
    if is_up "$1"; then
        health_of "$1"
        word_colour=$Y
        case $health in
            starting)   word=starting ;;
            stale)      word='no reply' ;;
            offline)    word=offline ;;
            connecting) word=reconnect ;;
            nolease)    word='no lease' ;;
            nocable)    word='no cable' ;;
            *)          word=up word_colour=$G ;;
        esac
    elif is_failed "$1"; then word=failed word_colour=$R
    else word=down word_colour=$DIM; fi
}
is_permanent() { systemctl -q is-enabled "nslanes@$1" 2>/dev/null; }
pids_in() { ip netns pids "$1" 2>/dev/null || true; }

# --- proxy ---------------------------------------------------------------------------------------------------
proxy_port() {
    local f=/etc/systemd/system/nslanes-proxy@$1.socket.d/port.conf
    [[ -r $f ]] || return 0    # no port yet
    sed -n 's/^ListenStream=127\.0\.0\.1:\([0-9][0-9]*\)$/\1/p' "$f" | head -n 1
}
proxy_on() { systemctl -q is-enabled "nslanes-proxy@$1.socket" 2>/dev/null; }
# proxy_state TUNNEL – off, or "PORT STATE": listening (waits for a connection), active (connections go through
# it), closing (the tunnel cannot come up, connections are closed), paused (on, but stopped with the tunnel until
# start or reboot; connections are closed meanwhile), failed
proxy_state() {
    local port st pid
    proxy_on "$1" && port=$(proxy_port "$1") && [[ -n $port ]] || { echo off; return 0; }
    if [[ -e /run/nslanes/paused/$1 ]]; then
        st=paused
    elif systemctl -q is-active "nslanes-proxy@$1.service"; then
        # without the tunnel the proxy only closes connections (its target is the non-existent no-tunnel.sock)
        pid=$(systemctl show -P MainPID "nslanes-proxy@$1.service")
        if [[ $(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null) == *no-tunnel.sock* ]]; then st=closing; else st=active; fi
    else
        st=$(systemctl is-active "nslanes-proxy@$1.socket" 2>/dev/null) || true
        case $st in active) st=listening ;; failed) ;; *) st=paused ;; esac
    fi
    echo "$port $st"
}
# Outside a UTF-8 locale (ssh without LANG) only ASCII: the terminal may not know the rest, and column(1) would print
# "—" (none) as \xe2\x80\x94
none=— sign_ok=✔ sign_bad=✖ sign_sel=❯ dots=… box=(╭ ╮ ╰ ╯ │ ─) utf8=1
if [[ $(locale charmap 2>/dev/null) != UTF-8 ]]; then
    none=- sign_ok=+ sign_bad=x sign_sel='>' dots=... box=(+ + + + '|' -) utf8=
fi
# plain TEXT – nslanes' own text in the characters the terminal knows
plain() {
    local s=$1
    if [[ -z $utf8 ]]; then
        s=${s//–/-} s=${s//—/-} s=${s//·/-} s=${s//…/...} s=${s//↑↓/up/down} s=${s//→/right} s=${s//←/left}
        s=${s//[![:print:]]/?}
    fi
    printf '%s' "$s"
}
proxy_text() {    # for the overview: none, :1081, :1081 active, :1081 paused
    local port st
    read -r port st <<<"$(proxy_state "$1")"
    if [[ $port == off ]]; then echo "$none"
    elif [[ $st == listening ]]; then echo ":$port"
    else echo ":$port $st"; fi
}

# Programs started in the tunnel without their child processes (Firefox = one name, not twenty); the proxy's
# own processes are shown in the proxy column instead
programs_in() {
    local -A in_ns=()
    local pid stat ppid comm names=()
    for pid in $(pids_in "$1"); do
        in_ns[$pid]=1
    done
    for pid in "${!in_ns[@]}"; do
        { stat=$(<"/proc/$pid/stat"); comm=$(<"/proc/$pid/comm"); } 2>/dev/null || continue
        read -r _ ppid _ <<<"${stat##*) }"
        [[ $comm == @(microsocks|systemd-socket-) ]] && continue    # the proxy (comm has at most 15 characters)
        [[ -n ${in_ns[$ppid]:-} ]] || names+=("$comm")
    done
    printable "${names[*]}"    # a program chooses its name itself
}

overview() {
    local t mode
    load_tunnels
    {
        printf 'TUNNEL\tTYPE\tSTATE\tMODE\tPROXY\tPROGRAMS\n'
        for t in "${tunnels[@]}"; do
            word_of "$t"
            if is_permanent "$t"; then mode=permanent; else mode="on demand"; fi
            printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$t" "${types[$t]}" "$word" "$mode" "$(proxy_text "$t")" "$(programs_in "$t")"
        done
    } | column -t -s $'\t'
}

