# --- main ----------------------------------------------------------------------------------------------------
# One block that ends with exit, read as a whole before it runs: bash reads a script as it goes, and a new version
# may be installed while this one waits for a program or a tunnel.
{
# dhcpcd runs its script without arguments; the tunnel comes from its -e (sudo never passes the environment on,
# and link-hook checks who called it)
if (( $# == 0 )) && [[ -n ${NSLANES_LINK:-} && -n ${reason:-} ]]; then
    set -- link-hook "$NSLANES_LINK"
fi
cmd=${1:-}
(( $# )) && shift
# an error in the settings must not keep a running tunnel from being taken down (or its scripts from working), nor nslanes
# from finding the helper; these need no settings
case $cmd in
    up|down|ovpn-up|link-hook|list|selftest|--version) ;;
    # the watcher too: without the settings it only does not know the exclusive group, whose lock it would take
    # and the proxy: ended at once, systemd would start it over and over and at last give up its port
    reap|reap-start|proxy) if (read_settings); then read_settings; else settings_bad=1; fi ;;
    *) read_settings ;;
esac
case $cmd in
    --version)
        echo "nslanes $VERSION api $API"
        ;;
    list)
        tunnels
        unused_files
        ;;
    selftest)
        echo "-4: $(family_status 4)"
        echo "-6: $(family_status 6)"
        ;;
    run)
        run_cmd "$@"
        ;;
    start|stop|enable|disable|proxy-on|proxy-off)
        (( $# == 1 )) || die "usage: nslanes-helper $cmd TUNNEL"
        unit=nslanes@$1.service
        socket=nslanes-proxy@$1.socket
        # what runs can be stopped, and switched off, also when its configuration has been removed
        known() {
            [[ $1 =~ $name_re && $cmd == @(stop|disable|proxy-off) ]] &&
                { systemctl -q is-active "$unit" || is_permanent "$1" || proxy_enabled "$1"; } || check_name "$1"
        }
        known "$1"
        if [[ $cmd == stop ]]; then lock_stopping "$1"; else lock "$1"; fi
        known "$1"    # again: it may have been removed while this waited
        case $cmd in
            start)
                bring_up "$1" || die "$err"
                watch_at_exit "$1"
                : >"$held_dir/$1"    # started by hand: up until it is stopped by hand
                # a watcher from before an upgrade does not know the mark
                systemctl stop "nslanes-reap-$1.service" 2>/dev/null || true
                proxy_resume "$1"
                ! proxy_enabled "$1" || systemctl start "$socket" || warn "$1 is up, but its proxy did not start"
                ;;
            # the proxy pauses too, otherwise its next connection would bring the tunnel straight back up
            stop)
                ! proxy_enabled "$1" || proxy_pause "$1"
                # the client has ended its user's programs, others' (or root's) may still be there
                ! has_pids "$1" || warn "programs that still run in $1 (of another user?) have no network now"
                systemctl stop "$unit"
                # stopped by hand: a failure before that is no news any more
                systemctl reset-failed "$unit" 2>/dev/null || true
                rm -f "$health_dir/$1.failed"
                ;;
            enable)
                bring_up "$1" permanent || die "$err"
                watch_at_exit "$1"
                proxy_resume "$1"
                systemctl enable -q "$unit"
                ! proxy_enabled "$1" || systemctl start "$socket" || warn "$1 is up, but its proxy did not start"
                ;;
            disable)    # only the next boot changes: what is up stays up until it is stopped
                ! systemctl -q is-active "$unit" || : >"$held_dir/$1"
                systemctl disable -q "$unit"
                ;;
            proxy-on)  proxy_on "$1" ;;
            proxy-off) unlock; proxy_off "$1" ;;
        esac
        unlock
        ;;
    up|down)
        (( $# == 1 )) || die "usage: nslanes-helper $cmd TUNNEL"
        # down also cleans up after a tunnel whose configuration has been removed meanwhile
        if [[ $cmd == up ]]; then check_name "$1"; else [[ $1 =~ $name_re ]] || die "invalid tunnel name: $1"; fi
        require_unit "$(tunnel_cgroup "$1")"
        if [[ $cmd == up ]]; then
            # a failed start leaves nothing behind (the trap runs where exit was called: not "$1" there)
            unit_tunnel=$1
            trap 'tunnel_down "$unit_tunnel"' EXIT
            rm -f "$health_dir/$1.failed"
            case $(tunnel_type "$1") in
                ovpn) ovpn_run "$1" ;;      # for the life of the tunnel; never returns
                link) link_up "$1" ;;       # with DHCP the same
                *)    wg_up "$1" ;;
            esac
            trap - EXIT
            # ready, then this process stays and watches the tunnel (a WireGuard tunnel or a static network port)
            systemd-notify --ready --status=up
            tunnel_watch "$1" "$(tunnel_type "$1")"
        fi
        tunnel_down "$1"
        # a proxy in there goes too: PartOf= passes on a stop, but not that the tunnel has ended by itself
        [[ $(proxy_where "$1") != inside ]] || env -u NOTIFY_SOCKET systemctl stop --no-block "nslanes-proxy@$1.service" 2>/dev/null || true
        rm -f "$held_dir/$1"
        reason_by_result "$1" "${SERVICE_RESULT:-success}"
        ;;
    ovpn-up)
        # OpenVPN adds its own arguments (device, MTU, addresses, init|restart): the values come from its
        # environment instead
        (( $# >= 1 )) || die "usage: nslanes-helper ovpn-up TUNNEL"
        check_name "$1"
        [[ $(tunnel_type "$1") == ovpn ]] || die "tunnel $1 is not an OpenVPN tunnel"
        require_ovpn_script "$1"
        ovpn_up "$1"
        ;;
    port)
        (( $# == 2 )) || die "usage: nslanes-helper port TUNNEL share|keep"
        port_cmd "$1" "$2"
        ;;
    link-hook)
        (( $# == 1 )) || die "usage: (dhcpcd's script, with NSLANES_LINK=TUNNEL)"
        check_name "$1"
        [[ $(tunnel_type "$1") == link ]] || die "tunnel $1 is not a network port"
        require_dhcp_script "$1"
        link_hook "$1"
        ;;
    proxy)
        (( $# == 1 )) && [[ $1 =~ $name_re ]] || die "usage: nslanes-helper proxy TUNNEL"
        require_unit "$(proxy_cgroup "$1")"
        proxy_serve "$1"
        ;;
    reap-start)
        (( $# == 1 )) && [[ $1 =~ $name_re ]] || die "usage: nslanes-helper reap-start TUNNEL"
        require_unit "$(proxy_cgroup "$1")"
        prepare_run_dir
        has_runs "$1" || true    # removes the marker of the ended proxy
        start_reaper "$1"
        ;;
    reap)
        # not check_name: a tunnel whose configuration has been removed is taken down all the same
        (( $# == 1 )) && [[ $1 =~ $name_re ]] || die "usage: nslanes-helper reap TUNNEL"
        require_unit "$(reap_cgroup "$1")"
        reap "$1"
        ;;
    *)
        die "usage: nslanes-helper run|start|stop|enable|disable|proxy-on|proxy-off|port|list|selftest|--version …"
        ;;
esac
exit
}
