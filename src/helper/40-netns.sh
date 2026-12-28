# --- the tunnel itself (nslanes@TUNNEL.service) --------------------------------------------------------------
# Values of a key from the [Interface] section, separated by spaces (key in lowercase)
interface_values() {
    awk -v key="$1" '
        /^[[:space:]]*\[/ { in_if = (tolower($0) ~ /^[[:space:]]*\[interface\]/); next }
        in_if {
            line = $0
            sub(/#.*/, "", line)
            eq = index(line, "=")
            if (!eq) next
            k = tolower(substr(line, 1, eq - 1))
            gsub(/[[:space:]]/, "", k)
            if (k != key) next
            v = substr(line, eq + 1)
            gsub(/[,[:space:]]+/, " ", v)
            printf "%s ", v
        }' "$2"
}

# nftables in the tunnel's namespace: the proxy (microsocks, uid 65534) must not reach the namespace's own
# addresses (services that programs in the tunnel bind to localhost or to all addresses) – only 127.0.0.1:1080,
# where systemd-socket-proxyd hands it the connections. Everything to a local address leaves through lo.
nft_rules() {
    cat <<EOF
table inet nslanes {
    chain output {
        type filter hook output priority filter; policy accept;
        meta skuid $nobody ip daddr 127.0.0.1 tcp dport 1080 accept
        meta skuid $nobody ip saddr 127.0.0.1 tcp sport 1080 accept
        meta skuid $nobody oifname "lo" meta l4proto tcp reject with tcp reset
        meta skuid $nobody oifname "lo" reject
    }
}
EOF
}
nft_ensure() {
    command -v nft >/dev/null || return 1
    # an older version of the rules is replaced
    if [[ $(ip netns exec "$1" nft list table inet nslanes 2>/dev/null) == *'reject with tcp reset'* ]]; then
        return 0
    fi
    ip netns exec "$1" nft delete table inet nslanes 2>/dev/null || true
    nft_rules | ip netns exec "$1" nft -f -
}

# ns_create TUNNEL – the namespace with lo, ping, nsswitch and the proxy's nftables rules (after removing
# leftovers of an unfinished run of nslanes; objects of the same name that nslanes did not create stay)
ns_create() {
    local name=$1 iface lo hi w words=()
    tunnel_down "$name"
    [[ ! -e /run/netns/$name ]] || die "a network namespace $name exists already – remove it (ip netns delete $name) or rename the tunnel"
    for iface in "wg-$name" "ov-$name"; do
        ! ip link show "$iface" >/dev/null 2>&1 || die "an interface $iface exists already in the main network – remove it or rename the tunnel"
    done
    prepare_run_dir
    : >"$owned_dir/$name"
    ip netns add "$name"
    ip -n "$name" link set lo up
    # ping without root: a new namespace allows unprivileged ICMP sockets to nobody – copy the main network's
    read -r lo hi </proc/sys/net/ipv4/ping_group_range
    ip netns exec "$name" sysctl -qw "net.ipv4.ping_group_range=$lo $hi"
    mkdir -p "/etc/netns/$name"
    # without resolve and mdns, which would ask outside the tunnel. ip netns exec replaces only files that exist in
    # /etc: a system that keeps the default in /usr/etc alone (openSUSE) must not ask outside in that default.
    if [[ -e /etc/nsswitch.conf ]]; then
        sed -E 's/^[[:space:]]*hosts[[:space:]:].*/hosts: files myhostname dns/' /etc/nsswitch.conf >"/etc/netns/$name/nsswitch.conf"
    elif [[ -r /usr/etc/nsswitch.conf ]]; then
        read -ra words <<<"$(sed -nE 's/^[[:space:]]*hosts[[:space:]:][[:space:]:]*//p' /usr/etc/nsswitch.conf | head -n 1)"
        for w in "${words[@]}"; do
            [[ $w == '['* || $w == *']' || $w =~ ^(files|dns|myhostname)$ ]] ||
                die "hosts: in /usr/etc/nsswitch.conf asks $w, which answers outside the tunnel – copy that file to /etc/nsswitch.conf, nslanes then leaves $w out in its tunnels"
        done
    fi
    if command -v nft >/dev/null; then
        nft_ensure "$name" || warn "nftables rules for the proxy could not be loaded in $name – its proxy stays closed"
    fi
}

# wg_read FILE LABEL – what nslanes itself uses of a WireGuard configuration: addrs, dns, mtu (LABEL: its name in
# messages)
addrs=() dns=() mtu=()
wg_read() {
    local conf=$1 label=$2
    [[ -r $conf ]] || die "$label is missing"
    command -v wg >/dev/null || die "wireguard-tools (wg) are not installed (WireGuard tunnels need them)"
    if grep -qiE '^[[:space:]]*(PreUp|PostUp|PreDown|PostDown|Table|SaveConfig)[[:space:]]*=' "$conf"; then
        warn "$label: PreUp/PostUp/PreDown/PostDown/Table/SaveConfig are ignored"
    fi
    read -ra addrs <<<"$(interface_values address "$conf")"
    read -ra dns <<<"$(interface_values dns "$conf")"
    read -ra mtu <<<"$(interface_values mtu "$conf")"
    (( ${#addrs[@]} )) || die "$label: Address is missing"
}

# wg_configure TUNNEL – keys, peers and endpoints. What wg says is never shown as it is: it quotes the line it does not
# understand, which may be a key. A server whose name cannot be resolved: a permanent tunnel comes up without the
# address (at boot the network may come later), the watcher finds it.
wg_configure() {
    local name=$1 conf=$conf_dir/$1.conf msg
    export WG_ENDPOINT_RESOLUTION_RETRIES=2
    ! wg setconf "wg-$name" <(wg-quick strip "$conf" 2>/dev/null) 2>/dev/null || return 0
    msg=$(wg setconf "wg-$name" <(wg-quick strip "$conf" 2>/dev/null |
        sed -E '/^[[:space:]]*Endpoint[[:space:]]*=[[:space:]]*(\[|[0-9.]+:)/I!{/^[[:space:]]*Endpoint[[:space:]]*=/Id}') 2>&1) ||
        { msg=${msg%%\`*}; die "$conf: wg refuses it: ${msg%: } – where is not shown, it may be a key"; }
    is_permanent "$name" || die "the name of the server (Endpoint in $conf) cannot be resolved – is this machine online?"
    warn "$name: the name of the server cannot be resolved yet"
}

wg_up() {
    local name=$1 conf=$conf_dir/$1.conf iface=wg-$1 routes a cidr d search=()
    wg_read "$conf" "$conf"

    ns_create "$name"
    ip link add "$iface" type wireguard
    wg_configure "$name"
    routes=$(wg show "$iface" allowed-ips | cut -f2- | tr -s ' \t' '\n\n')
    ip link set "$iface" netns "/run/netns/$name"    # a path: a bare name of digits would also be taken as a PID
    for a in "${addrs[@]}"; do
        ip -n "$name" address add "$a" dev "$iface" || die "$conf: the address $a was refused"
    done
    if (( ${#mtu[@]} )); then
        ip -n "$name" link set "$iface" mtu "${mtu[0]}" || die "$conf: the MTU ${mtu[0]} was refused"
    fi
    ip -n "$name" link set "$iface" up || die "$conf: $iface could not be brought up – has another program its ListenPort?"
    # Routes from AllowedIPs (0.0.0.0/0 and ::/0 = default route), as wg-quick does: not where one through the tunnel is
    # there already (Address with its network, 10.0.0.2/24, gives one)
    for cidr in $routes; do
        [[ $cidr == */* ]] || continue    # a peer without AllowedIPs: "(none)"
        if [[ $cidr == *:* ]]; then a=-6; else a=-4; fi
        [[ -n $(ip -n "$name" "$a" route show dev "$iface" match "$cidr" 2>/dev/null) ]] ||
            ip -n "$name" "$a" route add "$cidr" dev "$iface"
    done

    {
        echo "# nslanes: DNS from $conf"
        for d in "${dns[@]}"; do
            if [[ $d =~ ^[0-9.]+$ || $d == *:* ]]; then
                echo "nameserver $d"
            else
                search+=("$d")
            fi
        done
        if (( ${#search[@]} )); then
            echo "search ${search[*]}"
        fi
    } >"/etc/netns/$name/resolv.conf"
    if (( ! ${#dns[@]} )); then
        warn "$conf has no DNS – names will not resolve in the tunnel"
    fi
}

# resolv_write TUNNEL HEADER "SERVER …" "DOMAIN …" – /etc/netns/TUNNEL/resolv.conf from what a VPN server pushed
# or a DHCP server gave: only well-formed values, each once, at most 3 servers (glibc reads no more). Rewritten in
# place: programs already in the tunnel see the file through a bind mount of this inode. Status 1 when no server
# was written.
resolv_write() {
    local name=$1 out="# nslanes: $2"$'\n' d ns=0 servers=() domains=() search=()
    local -A dup=()
    read -ra servers <<<"$3"
    read -ra domains <<<"${4:-}"
    for d in "${servers[@]}"; do
        if [[ $d =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ || ( $d == *:* && $d =~ ^[0-9A-Fa-f:]+$ ) ]] &&
            [[ -z ${dup["s $d"]:-} ]] && (( ns < 3 )); then
            dup["s $d"]=1
            out+="nameserver $d"$'\n'
            ns=$(( ns + 1 ))
        fi
    done
    for d in "${domains[@]}"; do
        if [[ $d =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ && -z ${dup["d $d"]:-} ]]; then
            dup["d $d"]=1
            search+=("$d")
        fi
    done
    (( ${#search[@]} == 0 )) || out+="search ${search[*]}"$'\n'
    printf '%s' "$out" >"/etc/netns/$name/resolv.conf" || die "/etc/netns/$name/resolv.conf cannot be written"
    (( ns ))
}

