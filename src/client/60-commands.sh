# --- the options that manage tunnels -------------------------------------------------------------------------
# usage FORM… – ends nslanes: the option was not used as FORM says
usage() { die "usage: nslanes $*"; }

start_cmd() {
    (( $# == 1 )) || usage "--start TUNNEL"
    need_tunnel "$1"
    do_start "$1"
}

# orphan TUNNEL – its configuration has been removed, but it still runs, is permanent or has its proxy on: it can be stopped and switched
# off, nothing else is known about it
orphan() {
    [[ -z ${types[$1]:-} && $1 =~ ^[a-z0-9-]+$ ]] || return 1
    systemctl -q is-active "nslanes@$1.service" ||
        systemctl -q is-enabled "nslanes@$1.service" 2>/dev/null ||
        systemctl -q is-enabled "nslanes-proxy@$1.socket" 2>/dev/null
}

stop_cmd() {
    local yes=''
    if [[ ${1:-} == -y ]]; then yes=1; shift
    elif [[ ${2:-} == -y ]]; then yes=1; set -- "$1" "${@:3}"; fi
    (( $# == 1 )) || usage "--stop [-y] TUNNEL"
    load_tunnels
    if orphan "$1"; then
        h stop "$1" || return 1
        echo "$1 is down"
        return
    fi
    need_tunnel "$1"
    do_stop "$1" "$yes"
}

permanent_cmd() {
    (( $# == 2 )) && [[ $2 == @(on|off) ]] || usage "--permanent TUNNEL on|off"
    load_tunnels
    if [[ $2 == off ]] && orphan "$1"; then
        h disable "$1" || return 1
        echo "$1 no longer starts at boot"
        return
    fi
    need_tunnel "$1"
    do_permanent "$1" "$2"
}

# nslanes --proxy [TUNNEL [on|off]]
proxy_cmd() {
    local t any=''
    (( $# < 2 )) || { (( $# == 2 )) && [[ $2 == @(on|off) ]]; } || usage "--proxy [TUNNEL [on|off]]"
    load_tunnels
    if [[ ${2:-} == off ]] && orphan "$1"; then
        h proxy-off "$1" || return 1
        echo "proxy for $1 is off"
        return
    fi
    (( ! $# )) || need_tunnel "$1"
    if (( $# == 2 )); then do_proxy "$1" "$2"; return; fi
    load_state
    for t in "${tunnels[@]}"; do
        [[ -n ${st_port[$t]:-} && ${1:-$t} == "$t" ]] || continue
        printf '%-12s socks5h://127.0.0.1:%s  %s\n' "$t" "${st_port[$t]}" "${st_proxy[$t]}"
        any=1
    done
    [[ -n $any ]] || echo "$( (( $# )) && echo "the proxy of $1 is off" || echo "no proxy is on") (nslanes --proxy ${1:-TUNNEL} on)"
}

# nslanes --port [TUNNEL keep|share] – the network ports and who has them while their tunnel is down
port_cmd() {
    local t any=''
    (( $# == 0 )) || { (( $# == 2 )) && [[ $2 == @(keep|share) ]]; } || usage "--port [TUNNEL keep|share]"
    if (( $# )); then
        need_tunnel "$1"
        [[ ${types[$1]} == link ]] || die "$1 is not a network port (nslanes --port lists them)"
        # an administrator decides: sudo with a password, not the group's rule
        sudo "$helper" port "$1" "$2"
        return
    fi
    load_tunnels
    for t in "${tunnels[@]}"; do
        [[ ${types[$t]} == link ]] || continue
        if [[ -n ${shared[$t]:-} ]]; then printf '%-12s shared: the main network uses the port while no tunnel has it\n' "$t"
        else printf '%-12s only for nslanes\n' "$t"; fi
        any=1
    done
    [[ -n $any ]] || echo "there are no network ports (TUNNEL.link in $conf_dir)" >&2
}

version_cmd() {
    local out line
    echo "nslanes $VERSION"
    check_helper
    out=$(h --version)
    echo "helper ${out#nslanes }"
    out=$(h selftest)
    if [[ $out == *'-4: ok'*'-6: ok'* ]]; then
        echo "-4/-6: available"
        return 0
    fi
    while IFS= read -r line; do
        if [[ $line == *': ok' ]]; then
            echo "${line%%:*}: available"
        else
            echo "${line%%:*}: not available (${line#*: })"
        fi
    done <<<"$out"
}
