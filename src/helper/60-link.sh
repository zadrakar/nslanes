# --- network ports (TUNNEL.link) -----------------------------------------------------------------------------
# The whole port moves into the namespace: the main network never sees it (no routes, addresses or DNS from it,
# so the same addresses as elsewhere do not collide), and without the cable programs there have no network at
# all. Whatever manages the network must leave the port alone (README). The configuration, read, never sourced
# (the keys between the two marks are also in the manual page):
# man: link keys
#   DEVICE=NAME or MAC=aa:bb:cc:dd:ee:ff     the port
#   ADDRESS=ADDR/PREFIX … [GATEWAY=ADDR …]    static addresses (IPv4/IPv6); a default route per family
#   DHCP=yes                                 address, gateway and DNS from the network (dhcpcd)
#   DNS=ADDR …                               DNS servers (instead of DHCP's)
#   SHARE=yes                                the main network may use the port while the tunnel is down: the
#                                            tunnel takes it from NetworkManager or systemd-networkd at start
#                                            and gives it back (otherwise they must leave it alone)
# man: end
ip4_re='^[0-9]{1,3}(\.[0-9]{1,3}){3}$'
ip6_re='^[0-9A-Fa-f]*:[0-9A-Fa-f:]*$'
link_dev='' link_mac='' link_dhcp='' link_share='' link_addrs=() link_gws=() link_dns=()
# yes_no WORD – sets yes (1 or empty); status 1 when it is neither
yes=''
yes_no() {
    case ${1,,} in
        yes|true|on|1)  yes=1 ;;
        no|false|off|0) yes='' ;;
        *)              yes=''; return 1 ;;
    esac
}
link_read() {
    local conf=$conf_dir/$1.link line key v vals n=0 gw4='' gw6=''
    link_dev='' link_mac='' link_dhcp='' link_share='' link_addrs=() link_gws=() link_dns=()
    [[ -r $conf ]] || die "$conf is missing"
    while IFS= read -r line || [[ -n $line ]]; do
        n=$(( n + 1 ))
        line=${line%%#*}
        [[ $line =~ ^[[:space:]]*$ ]] && continue
        [[ $line =~ ^[[:space:]]*([A-Z]+)[[:space:]]*=[[:space:]]*(.*[^[:space:]]|)[[:space:]]*$ ]] ||
            die "$conf, line $n: not KEY=value"
        key=${BASH_REMATCH[1]}
        read -ra vals <<<"${BASH_REMATCH[2]//,/ }"
        case $key in
            DEVICE)
                [[ ${#vals[@]} == 1 && ${vals[0]} =~ ^[A-Za-z0-9_.-]{1,15}$ ]] ||
                    die "$conf: DEVICE takes the name of one network device"
                link_dev=${vals[0]}
                ;;
            MAC)
                [[ ${#vals[@]} == 1 && ${vals[0],,} =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]] ||
                    die "$conf: MAC takes one MAC address (aa:bb:cc:dd:ee:ff)"
                link_mac=${vals[0],,}
                ;;
            ADDRESS)
                for v in "${vals[@]}"; do
                    [[ ${v%/*} =~ $ip4_re && ${v#*/} =~ ^[0-9]{1,2}$ ]] ||
                        [[ ${v%/*} =~ $ip6_re && ${v#*/} =~ ^[0-9]{1,3}$ ]] ||
                        die "$conf: ADDRESS takes addresses with their prefix length (192.168.1.100/24): $v"
                    link_addrs+=("$v")
                done
                ;;
            GATEWAY)
                for v in "${vals[@]}"; do
                    if [[ $v =~ $ip4_re ]]; then
                        [[ -z $gw4 ]] || die "$conf: GATEWAY takes one IPv4 gateway at most"
                        gw4=$v
                    elif [[ $v =~ $ip6_re ]]; then
                        [[ -z $gw6 ]] || die "$conf: GATEWAY takes one IPv6 gateway at most"
                        gw6=$v
                    else
                        die "$conf: GATEWAY takes addresses: $v"
                    fi
                    link_gws+=("$v")
                done
                ;;
            DNS)
                for v in "${vals[@]}"; do
                    [[ $v =~ $ip4_re || $v =~ $ip6_re ]] || die "$conf: DNS takes addresses of servers: $v"
                    link_dns+=("$v")
                done
                ;;
            DHCP|SHARE)
                yes_no "${vals[*]}" || die "$conf: $key is yes or no"
                if [[ $key == DHCP ]]; then link_dhcp=$yes; else link_share=$yes; fi
                ;;
            *)
                die "$conf: unknown key $key (known: DEVICE MAC ADDRESS GATEWAY DNS DHCP SHARE)"
                ;;
        esac
    done <"$conf"
    [[ -n $link_dev$link_mac ]] || die "$conf: DEVICE= or MAC= is missing (which port)"
    [[ -z $link_dev || -z $link_mac ]] || die "$conf: DEVICE= and MAC= together – keep one"
    if [[ -n $link_dhcp ]]; then
        (( ${#link_addrs[@]} + ${#link_gws[@]} == 0 )) || die "$conf: DHCP=yes and ADDRESS/GATEWAY together – keep one"
    else
        (( ${#link_addrs[@]} )) || die "$conf: ADDRESS= or DHCP=yes is missing"
    fi
}

# link_shared TUNNEL – SHARE=yes in its configuration (for the list: a broken file is not shared)
link_shared() { (link_read "$1" 2>/dev/null; [[ -n $link_share ]]); }

# link_mac_of DEVICE – its permanent MAC address when the driver reports one, else the current one. From ip's own
# part of the line: for a device with SR-IOV the line goes on with the MAC addresses of its virtual functions.
link_mac_of() {
    local line
    line=$(ip -o link show dev "$1" 2>/dev/null) || return 0
    line=${line%%" vf "*}
    if [[ $line =~ \ permaddr\ ([0-9a-f:]{17}) || $line =~ \ link/ether\ ([0-9a-f:]{17}) ]]; then
        echo "${BASH_REMATCH[1]}"
    fi
}

# link_find – the port in the main network, by DEVICE= or MAC= (sets link_dev). Only a physical port (also on
# USB): a virtual device with the same MAC address – a VLAN, a macvlan on the main network – is never taken.
ports_with_mac() {
    local d
    for d in /sys/class/net/*; do
        [[ -e $d/device ]] || continue
        [[ $(<"$d/address") != "$1" && $(link_mac_of "${d##*/}") != "$1" ]] || echo "${d##*/}"
    done
}
link_find() {
    local found=()
    if [[ -n $link_mac ]]; then
        mapfile -t found < <(ports_with_mac "$link_mac")
        (( ${#found[@]} )) ||
            die "no network port with the MAC address $link_mac in the main network (not plugged in, or another tunnel has it)"
        (( ${#found[@]} == 1 )) || die "several network ports have the MAC address $link_mac (${found[*]}) – name one with DEVICE="
        link_dev=${found[0]}
    fi
    [[ $link_dev =~ ^[A-Za-z0-9_.-]{1,15}$ ]] && ip link show dev "$link_dev" >/dev/null 2>&1 ||
        die "network device $link_dev is not in the main network (not plugged in, or another tunnel has it)"
}

# (one that does not answer in time, status 124, runs)
nm_running() {
    local out rc=0
    command -v nmcli >/dev/null || return 1
    out=$(timeout 5 nmcli -t -g RUNNING general 2>/dev/null) || rc=$?
    [[ $out == running || $rc == 124 ]]
}
# nm_state DEVICE – NetworkManager's state of it: "10 (unmanaged)" …, nothing for one it does not know (status 10), "?" when
# it cannot be asked
nm_state() {
    local out rc=0
    out=$(timeout 5 nmcli -t -g GENERAL.STATE device show "$1" 2>/dev/null) || rc=$?
    case $rc in 0) echo "$out" ;; 10) ;; *) echo '?' ;; esac
}
# nm_leaves STATE – unmanaged, or not known to it at all (100 is "connected")
nm_leaves() { [[ -z $1 || $1 =~ ^10($|\ ) ]]; }

# link_check TUNNEL – refuse a port that must not move: lo, a virtual device, Wi-Fi, a port of a bridge or bond, one that
# carries VLANs or other devices, one the main network uses (a wrong DEVICE, or the network manager configured
# it: moving it could cut the machine off) and one a network manager manages: whenever the tunnel is down, it
# would configure the port – with the device on the desk's DHCP server even the main network's routes and DNS.
# SHARE=yes says the main network may use the port: then only the first checks apply.
link_check() {
    local name=$1 dev=$link_dev s=/sys/class/net/$link_dev a state idx
    local fix="nslanes --port $name keep, or SHARE=yes (README)"
    [[ $dev != lo ]] || die "lo cannot be a tunnel's port"
    [[ -e $s/device ]] || die "$dev is not a network port of this machine but a virtual device – not supported"
    [[ ! -e $s/wireless && ! -e $s/phy80211 ]] || die "$dev is a Wi-Fi device – Wi-Fi ports are not supported yet"
    [[ ! -e $s/master ]] || die "$dev belongs to a bridge or bond – it cannot move on its own"
    a=$(compgen -G "$s/upper_*" | sed 's|.*/upper_||' | xargs) || a=
    [[ -z $a ]] || die "$dev carries other network devices ($a) – they would lose it"
    [[ -z $link_share ]] || return 0
    a=$(ip -o address show dev "$dev" scope global | awk '{ print $4 }' | xargs)
    [[ -z $a ]] || die "$dev is in use by the main network (address $a) – the network manager must leave the port to nslanes: $fix"
    [[ -z $(ip route show default dev "$dev" 2>/dev/null; ip -6 route show default dev "$dev" 2>/dev/null) ]] ||
        die "$dev carries a default route of the main network – the network manager must leave the port to nslanes: $fix"
    if nm_running; then
        state=$(nm_state "$dev")
        [[ $state != '?' ]] || die "NetworkManager does not say whether it manages $dev – try again"
        nm_leaves "$state" ||
            die "NetworkManager manages $dev – it would configure the port whenever the tunnel is down: $fix"
    fi
    idx=$(<"$s/ifindex")
    if [[ -r /run/systemd/netif/links/$idx ]] && systemctl -q is-active systemd-networkd 2>/dev/null &&
        grep -qxE 'ADMIN_STATE=(configuring|configured|failed)' "/run/systemd/netif/links/$idx"; then
        die "systemd-networkd manages $dev – it would configure the port whenever the tunnel is down: make it leave the port alone, or SHARE=yes (README)"
    fi
}

# link_up TUNNEL – the port into the namespace, then static addresses, or DHCP for the life of the tunnel
link_up() {
    local name=$1 dev mac a gw i
    link_read "$name"
    [[ -z $link_dhcp ]] || command -v dhcpcd >/dev/null ||
        die "dhcpcd is not installed (DHCP=yes needs it; on Debian and Ubuntu the package dhcpcd-base)"
    tunnel_down "$name"    # a port left in an unfinished namespace comes back first
    link_find
    link_check "$name"
    dev=$link_dev
    mac=$(<"/sys/class/net/$dev/address") || die "$dev has just gone from the main network (another tunnel took it?)"
    ns_create "$name"
    # remembered before the move: tunnel_down returns this port and nothing else, with its MTU
    echo "$dev $mac $(<"/sys/class/net/$dev/mtu")" >"$tmp_dir/$name.port"
    ip link set "$dev" netns "/run/netns/$name" || die "$dev cannot move into a network namespace"
    # the device checked above, not another one that took its name in the meantime
    [[ $(ip -n "$name" -o link show dev "$dev" 2>/dev/null) == *" link/ether $mac "* ]] ||
        die "$dev changed while it was moving into the tunnel"
    ip -n "$name" link set "$dev" up
    for a in "${link_addrs[@]}"; do
        ip -n "$name" address add "$a" dev "$dev" || die "$dev: the address $a was refused"
    done
    for gw in "${link_gws[@]}"; do
        ip -n "$name" route add default via "$gw" dev "$dev" ||
            die "$dev: the gateway $gw was refused (is it in the network of ADDRESS?)"
    done
    if (( ${#link_dns[@]} )); then
        resolv_write "$name" "DNS from $conf_dir/$name.link" "${link_dns[*]}"
    elif [[ -n $link_dhcp ]]; then
        echo "# nslanes: DNS from the DHCP server on $dev (written with the lease)" >"/etc/netns/$name/resolv.conf"
    else
        echo "# nslanes: no DNS (DNS= in $conf_dir/$name.link)" >"/etc/netns/$name/resolv.conf"
    fi
    [[ -z $link_dhcp ]] || link_dhcp_run "$name"    # never returns
    # an IPv6 address can be used once duplicate address detection is over (about a second with a cable)
    for (( i = 0; i < 20; i++ )); do
        [[ -n $(ip -n "$name" -6 address show dev "$dev" tentative) ]] || break
        sleep 0.1
    done
}

