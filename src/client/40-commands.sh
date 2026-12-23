# nslanes --proxy [TUNNEL on|off]
proxy_cmd() {
    local t port st any='' list
    if (( $# == 0 )); then
        list=$(list_tunnels)    # its failure ends nslanes
        for t in $list; do
            read -r port st <<<"$(proxy_state "$t")"
            [[ $port != off ]] || continue
            printf '%-12s socks5://127.0.0.1:%s  %s\n' "$t" "$port" "$st"
            any=1
        done
        [[ -n $any ]] || echo "no tunnel has a proxy on (nslanes --proxy TUNNEL on)"
        return 0
    fi
    (( $# == 2 )) && [[ $2 == @(on|off) ]] || die "usage: nslanes --proxy [TUNNEL on|off]"
    h "proxy-$2" "$1" || exit 1
    if [[ $2 == on ]]; then
        echo "proxy for $1: socks5://127.0.0.1:$(proxy_port "$1")"
    else
        echo "proxy for $1 is off"
    fi
}

# nslanes --port [TUNNEL keep|share] – the network ports and who has them while their tunnel is down
port_cmd() {
    local t any=
    load_tunnels
    if (( $# == 0 )); then
        for t in "${tunnels[@]}"; do
            [[ ${types[$t]} == link ]] || continue
            if [[ -n ${shared[$t]:-} ]]; then
                printf '%-12s shared: the main network uses the port while no tunnel has it\n' "$t"
            else
                printf '%-12s only for nslanes\n' "$t"
            fi
            any=1
        done
        [[ -n $any ]] || echo "no network port tunnels (TUNNEL.link in /etc/nslanes/tunnels)" >&2
        return 0
    fi
    (( $# == 2 )) && [[ $2 == @(keep|share) ]] || die "usage: nslanes --port [TUNNEL keep|share]"
    [[ ${types[$1]:-} == link ]] || die "$1 is not a network port tunnel (nslanes --port lists them)"
    # an administrator decides: sudo with a password, not the group's rule
    sudo "$helper" port "$1" "$2"
}

version_cmd() {
    local out line
    echo "nslanes $VERSION"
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

