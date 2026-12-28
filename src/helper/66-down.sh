# --- taking a tunnel down, whatever its type -----------------------------------------------------------------
# Removes the tunnel only when nslanes created it (its mark in /run/nslanes/owned)
tunnel_down() {
    local name=$1 iface dev mac mtu IFS=$' \t\n'    # also from a trap that ran in the middle of IFS= read
    [[ -e $owned_dir/$name ]] || return 0
    for iface in "wg-$name" "ov-$name"; do
        ip -n "$name" link delete "$iface" 2>/dev/null || true    # programs inside lose the network at once
        ip link delete "$iface" 2>/dev/null || true               # an unfinished start: still in the main network
    done
    # A network port goes back to the main network now, without addresses, down and with its MTU: the kernel would
    # return it only when the namespace is destroyed, which a program still running there delays. Only the port
    # link_up moved – by path: "netns 1" would mean a namespace called 1 before PID 1.
    if [[ -r $tmp_dir/$name.port ]] && read -r dev mac mtu <"$tmp_dir/$name.port" &&
        [[ $(ip -n "$name" -o link show dev "$dev" 2>/dev/null) == *" link/ether $mac "* ]]; then
        ip -n "$name" address flush dev "$dev" 2>/dev/null || true
        ip -n "$name" link set "$dev" down 2>/dev/null || true
        [[ ! $mtu =~ ^[0-9]+$ ]] || ip -n "$name" link set "$dev" mtu "$mtu" 2>/dev/null || true
        ip -n "$name" link set "$dev" netns /proc/1/ns/net 2>/dev/null || warn "$dev could not go back to the main network"
    fi
    ip netns delete "$name" 2>/dev/null || true
    # only nslanes' own files: an administrator may have more there (hosts …)
    rm -f "/etc/netns/$name/resolv.conf" "/etc/netns/$name/nsswitch.conf"
    rmdir "/etc/netns/$name" 2>/dev/null || true
    rm -f "$health_dir/$name" "$health_dir/.$name".*
    rm -f "$owned_dir/$name" "$runs_dir/.used.$name" "$ovpn_dir/$name.conf" "$ovpn_dir/$name.conf.tmp" \
        "$tmp_dir/$name.dhcpcd.conf" "$tmp_dir/$name.lease" "$tmp_dir/$name.port" \
        "$tmp_dir/$name".*.resolv    # of -4/-6, when the keeper was killed too
}

