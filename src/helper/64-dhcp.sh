# link_dhcp_run TUNNEL – dhcpcd in the namespace for the life of the tunnel, a child of this process (its script
# checks that). Its script is this helper, never dhcpcd-run-hooks, which would hand the DNS servers to the main
# network's resolver and could set the machine's hostname. It gets its own empty /run/dhcpcd and /var/lib/dhcpcd
# (tmpfs, nothing executable): a dhcpcd that manages the main network would otherwise receive the request, and
# its privileged part, which writes there for the unprivileged one that reads the network, can reach nothing of
# the main network's dhcpcd. No vendor class (dhcpcd would send its version and the kernel's) and no host name
# are sent. dhcpcd keeps asking for ever (even with -t when it does not fork), so the first lease is waited for
# here. dhcpcd logs to the journal itself.
link_dhcp_run() {
    local name=$1 dev=$link_dev conf=$tmp_dir/$1.dhcpcd.conf lease=$tmp_dir/$1.lease fd pid line last='' rc reason=''
    local stopping='' touched start
    uptime_now; start=$up_now touched=$up_now
    cat >"$conf" <<EOF
# nslanes: DHCP on $dev for the tunnel $name. IPv4 only: the kernel takes IPv6 addresses from router advertisements.
option domain_name_servers, domain_name, domain_search, classless_static_routes, interface_mtu
require dhcp_server_identifier
noipv4ll
vendorclassid
EOF
    rm -f "$lease"
    # -B no fork, -4 IPv4 only, -t 0 no timeout of its own, -f this configuration, -c this script, -e its environment
    # shellcheck disable=SC2016    # expanded by sh
    coproc DHCPCD {
        exec env -u NOTIFY_SOCKET ip netns exec "$name" sh -c '
            for d in /run/dhcpcd /var/lib/dhcpcd; do
                mkdir -p "$d" && mount -t tmpfs -o mode=0755,size=1m,noexec,nosuid,nodev nslanes "$d" || exit 1
            done
            exec "$@"' sh \
            dhcpcd -B -4 -t 0 -f "$conf" -c "$HELPER" -e "NSLANES_LINK=$name" \
            -e "NSLANES_NOTIFY_SOCKET=${NOTIFY_SOCKET:-}" "$dev" </dev/null 2>&1
    }
    pid=$DHCPCD_PID
    ! is_permanent "$name" || start=''    # up at once, the lease comes when it comes
    ready_early "$name"
    exec {fd}<&"${DHCPCD[0]}"
    # From here on the unit's ExecStopPost cleans up, once dhcpcd has ended: on stop this process forwards the
    # signal and waits, because dhcpcd's last calls of its script must still find it. (The EXIT trap of "up" would
    # also run in the middle of the read below, with its empty IFS.)
    trap - EXIT
    trap 'stopping=1; kill -TERM "$pid" 2>/dev/null' TERM INT HUP
    set +e
    while :; do
        uptime_now
        (( up_now - touched < 25 )) || { health_touch "$name"; touched=$up_now; }
        # looked at each time, not only when dhcpcd is silent: a network can make it say something every second
        if [[ -n $start && -z $reason && ! -e $lease ]] && (( up_now - start >= 30 )); then
            reason="no lease from a DHCP server on $dev within 30 s (is the cable plugged in, does that network have DHCP?)"
            kill -TERM "$pid" 2>/dev/null
        fi
        # dhcpcd logs to the journal (syslog) itself: its copy on stderr is only kept for the message below;
        # what its script (this helper) says goes to the journal from here
        if IFS= read -r -t 1 -u "$fd" line; then
            last=$line
            [[ $line != nslanes:* ]] || printf '%s\n' "$line" >&2
        elif (( $? <= 128 )); then    # not the timeout: dhcpcd has ended
            break
        fi
    done
    wait "$pid"
    rc=$?
    set -e
    [[ -z $stopping ]] || exit 0
    die "${reason:-dhcpcd ended (exit status $rc${last:+, last: $last})}"
}

# link_hook TUNNEL – dhcpcd's script, after dhcpcd itself has set the address and routes: DNS from the lease,
# and ready at the first one
# shellcheck disable=SC2154    # reason, interface, ifcarrier and new_* are set by dhcpcd
link_hook() {
    local name=$1
    link_read "$name"
    interface=$(printable "${interface:-?}")
    # without a lease the carrier decides, not the reason: a pulled cable gives NOCARRIER and a second later EXPIRE
    case ${reason:-} in
        BOUND|RENEW|REBIND|REBOOT|INFORM|STATIC) ;;
        STOP|STOPPED|RELEASE|DEPARTED) ;;    # the tunnel is going down
        *) if [[ ${ifcarrier:-} == down ]]; then health_write "$name" nocable "no cable on ${interface:-?}"
           else health_write "$name" nolease "no lease from a DHCP server on ${interface:-?}"; fi ;;
    esac
    case ${reason:-} in
        BOUND|RENEW|REBIND|REBOOT|INFORM|STATIC)
            if (( ${#link_dns[@]} == 0 )); then
                resolv_write "$name" "DNS from the DHCP server on ${interface:-?}" "${new_domain_name_servers:-}" \
                    "${new_domain_search:-${new_domain_name:-}}" ||
                    warn "the DHCP server on ${interface:-?} gave no DNS server – names will not resolve in the tunnel"
            fi
            : >"$tmp_dir/$name.lease"
            ready
            health_write "$name" ok "lease ${new_ip_address:-} on ${interface:-}"
            ;;
        EXPIRE|NAK|NOCARRIER|RELEASE|STOP|DEPARTED)
            (( ${#link_dns[@]} )) ||
                echo "# nslanes: no lease on ${interface:-?} at the moment ($reason)" >"/etc/netns/$name/resolv.conf"
            ;;
    esac
}

