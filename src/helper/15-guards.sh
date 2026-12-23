# --- unit-only subcommands -----------------------------------------------------------------------------------
# The real barrier is sudoers, which does not allow these subcommands. In addition the process must be the
# unit's main or control process as the system manager sees it, and its cgroup line the unit's own one (the
# last component alone could be imitated with systemd-run --user; a cgroup namespace can fake the whole line,
# but not the PID systemd has recorded). Needs the unified cgroup hierarchy (cgroup v2).
require_unit() {
    local want=$1 unit=${1##*/} cg main ctl
    cg=$(</proc/self/cgroup)
    # without NOTIFY_SOCKET: systemctl would send it messages that systemd refuses (and logs) from a child
    main=$(env -u NOTIFY_SOCKET systemctl show -P MainPID "$unit" 2>/dev/null) || main=
    ctl=$(env -u NOTIFY_SOCKET systemctl show -P ControlPID "$unit" 2>/dev/null) || ctl=
    [[ $cg == "0::$want" && ( $$ == "$main" || $$ == "$ctl" ) ]] ||
        die "this subcommand runs only from its own unit ($unit)"
}
# OpenVPN's up script: in the tunnel's unit, a child of openvpn, which is a child of the unit's main process
require_ovpn_script() {
    local unit=nslanes@$1.service cg main stat gp
    cg=$(</proc/self/cgroup)
    main=$(env -u NOTIFY_SOCKET systemctl show -P MainPID "$unit" 2>/dev/null) || main=
    stat=$(<"/proc/$PPID/stat") 2>/dev/null || stat=
    read -r _ gp _ <<<"${stat##*) }"
    [[ $cg == "0::$(tunnel_cgroup "$1")" && $(<"/proc/$PPID/comm") == openvpn && -n $main && $gp == "$main" ]] ||
        die "this subcommand runs only as OpenVPN's up script in its own unit ($unit)"
}
# dhcpcd's script (a network port): in the tunnel's unit, run by dhcpcd's privileged process, a child of the
# dhcpcd that is a child of the unit's main process (one or two dhcpcd processes in between)
require_dhcp_script() {
    local unit=nslanes@$1.service cg main p=$PPID n=0 comm stat
    cg=$(</proc/self/cgroup)
    main=$(env -u NOTIFY_SOCKET systemctl show -P MainPID "$unit" 2>/dev/null) || main=
    while (( n < 3 )); do
        comm=$(<"/proc/$p/comm") 2>/dev/null || comm=
        [[ $comm == dhcpcd ]] || break
        stat=$(<"/proc/$p/stat") 2>/dev/null || stat=
        read -r _ p _ <<<"${stat##*) }"
        n=$(( n + 1 ))
    done
    [[ $cg == "0::$(tunnel_cgroup "$1")" ]] && (( n >= 1 )) && [[ -n $main && $p == "$main" ]] ||
        die "this runs only as dhcpcd's script in the tunnel's own unit ($unit)"
}
tunnel_cgroup() { echo "/system.slice/system-nslanes.slice/nslanes@$1.service"; }
proxy_cgroup()  { printf '%s\n' '/system.slice/system-nslanes\x2dproxy.slice/'"nslanes-proxy@$1.service"; }
reap_cgroup()   { echo "/system.slice/nslanes-reap-$1.service"; }

