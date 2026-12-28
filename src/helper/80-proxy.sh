# --- SOCKS5 proxy --------------------------------------------------------------------------------------------
proxy_dropin() { echo "$dropin_dir/nslanes-proxy@$1.socket.d/port.conf"; }
proxy_port() {
    local f
    f=$(proxy_dropin "$1")
    [[ -r $f ]] || return 0    # no port yet
    sed -n 's/^ListenStream=127\.0\.0\.1:\([0-9][0-9]*\)$/\1/p' "$f" | head -n 1
}
proxy_enabled() { systemctl -q is-enabled "nslanes-proxy@$1.socket" 2>/dev/null; }
# "stop" pauses the proxy: its socket keeps the port (so that no other local user can take it over while
# programs still point at it), but connections are closed instead of bringing the tunnel back up
proxy_pause()  { prepare_run_dir; : >"$paused_dir/$1"; systemctl stop "nslanes-proxy@$1.service" 2>/dev/null || true; }
proxy_resume() {
    rm -f "$paused_dir/$1"
    # one that only closes connections would go on with it for a while; the next connection starts it anew
    ! proxy_closing "$1" || systemctl stop "nslanes-proxy@$1.service" 2>/dev/null || true
}
# proxy_where TUNNEL – where its service runs: outside the tunnel (it only closes connections), inside, or nothing
proxy_where() {
    local pid net
    pid=$(env -u NOTIFY_SOCKET systemctl show -P MainPID "nslanes-proxy@$1.service" 2>/dev/null) && (( ${pid:-0} )) &&
        net=$(readlink "/proc/$pid/ns/net") || return 0
    if [[ $net == "$(readlink /proc/1/ns/net)" ]]; then echo outside; else echo inside; fi
}
proxy_closing() { [[ $(proxy_where "$1") == outside ]]; }

# proxy_free_port FROM – the first port from there that no other tunnel has and nothing listens on
proxy_free_port() {
    local f p taken=" "
    for f in "$dropin_dir"/nslanes-proxy@*.socket.d/port.conf; do
        [[ -e $f ]] || continue
        taken+="$(sed -n 's/^ListenStream=.*:\([0-9][0-9]*\)$/\1/p' "$f" | xargs) "
    done
    for (( p = $1; p < port_base + 119; p++ )); do
        [[ $taken == *" $p "* ]] && continue
        # of the main network, also when called from a shell in a tunnel
        [[ -n $(nsenter --net=/proc/1/ns/net -- ss -Hltn "sport = :$p") ]] && continue
        echo "$p"
        return 0
    done
    die "no free port for the proxy between $port_base and $(( port_base + 118 ))"
}

proxyd() {
    local p
    for p in /usr/lib/systemd/systemd-socket-proxyd /lib/systemd/systemd-socket-proxyd; do
        [[ -x $p ]] && { echo "$p"; return 0; }
    done
    return 1
}

proxy_on() {
    local name=$1 port dropin tries
    command -v microsocks >/dev/null || die "microsocks is not installed (the proxy needs it)"
    command -v nft >/dev/null || die "nftables (nft) is not installed (the proxy needs it)"
    proxyd >/dev/null || die "systemd-socket-proxyd is not installed (the proxy needs it)"
    systemctl cat nslanes-proxy@.socket >/dev/null 2>&1 || die "the unit nslanes-proxy@.socket is not installed"
    dropin=$(proxy_dropin "$name")
    port=$(proxy_port "$name")
    proxy_resume "$name"
    if [[ -n $port ]]; then    # it stays the same: programs point at it
        proxy_listen "$name" ||
            die "the proxy for $name did not start, is port $port taken? (journalctl -u nslanes-proxy@$name.socket)"
        return 0
    fi
    # Nothing listens on a port that somebody has only bound, and somebody may take one just now: when systemd does not
    # get it, the next one, instead of one that never works
    port=$port_base
    for (( tries = 0; tries < 20; tries++ )); do
        shared_lock
        port=$(proxy_free_port "$port")
        mkdir -p "${dropin%/*}"
        printf '# nslanes: port of the SOCKS5 proxy into the tunnel %s (kept by nslanes --proxy)\n[Socket]\nListenStream=127.0.0.1:%s\n' \
            "$name" "$port" >"$dropin.tmp"
        mv -f "$dropin.tmp" "$dropin"
        shared_unlock
        systemctl daemon-reload
        ! proxy_listen "$name" 2>/dev/null || return 0
        systemctl disable -q "nslanes-proxy@$name.socket" 2>/dev/null || true
        rm -f "$dropin"
        rmdir "${dropin%/*}" 2>/dev/null || true
        port=$(( port + 1 ))
    done
    systemctl daemon-reload
    die "the proxy for $name did not start on any of $tries ports (journalctl -u nslanes-proxy@$name.socket)"
}
# (two steps: "enable --now" of systemd 255, Ubuntu 24.04, succeeds also when the start fails)
proxy_listen() {
    systemctl reset-failed "nslanes-proxy@$1.socket" 2>/dev/null || true
    systemctl enable -q "nslanes-proxy@$1.socket" && systemctl start "nslanes-proxy@$1.socket"
}

proxy_off() {
    proxy_resume "$1"
    systemctl disable -q --now "nslanes-proxy@$1.socket" 2>/dev/null || true
    systemctl stop "nslanes-proxy@$1.service" 2>/dev/null || true
}

# nslanes-proxy@TUNNEL.service, with the listening socket from systemd as fd 3 (LISTEN_PID = this PID, so the
# final step is exec, never a fork): bring the tunnel up, start microsocks in it as nobody on 127.0.0.1:1080 and
# replace itself with systemd-socket-proxyd inside the namespace, which passes the connections to microsocks and
# ends after 5 minutes without one. When that is not possible (the tunnel cannot come up), systemd-socket-proxyd
# stays in the main network and closes connections (its target does not exist) until 10 s pass without one.
proxy_serve() {
    local name=$1 proxyd_bin i pid marker listener
    local drop=(setpriv --reuid="$nobody" --regid="$nobody" --clear-groups --no-new-privs --)
    local hide=(sh -c "$hide_sh" "$name" '' "$keep_sh")
    nscd_prepare
    proxyd_bin=$(proxyd) || die "systemd-socket-proxyd is not installed"
    if [[ -z $(tunnel_type "$name") ]]; then
        warn "the tunnel $name has no configuration any more – closing connections"
    elif [[ -n $settings_bad ]]; then
        warn "the settings have an error – closing connections"    # which one has been said
    elif [[ -e $paused_dir/$name ]]; then
        warn "the proxy is paused (the tunnel was stopped; nslanes --start resumes it) – closing connections"
    elif ! command -v microsocks >/dev/null; then
        warn "microsocks is not installed – closing connections"
    else
        lock "$name"
        if bring_up "$name" proxy; then
            marker=$runs_dir/$name.$$
            : >"$marker"
            unlock
            if ! nft_ensure "$name"; then
                warn "nftables rules could not be loaded in $name – closing connections"
            else
                # fd 3 (the listening socket) must not stay open in microsocks. Older microsocks (before 1.0.4)
                # has no -q: then its log (the targets of connections) goes nowhere instead of the journal.
                if [[ $(microsocks -h 2>&1) == *' -q '* ]]; then
                    ip netns exec "$name" "${hide[@]}" "${drop[@]}" microsocks -q -i 127.0.0.1 -p 1080 3>&- </dev/null &
                else
                    ip netns exec "$name" "${hide[@]}" "${drop[@]}" microsocks -i 127.0.0.1 -p 1080 3>&- </dev/null >/dev/null 2>&1 &
                fi
                pid=$!    # ip netns exec, sh and setpriv exec, so this is microsocks itself
                for (( i = 0; i < 100; i++ )); do
                    # the listener must be nobody's, so microsocks: a program in the tunnel could hold the port first
                    # and would then receive everybody's proxy connections. By the socket's owner: a process can
                    # choose its name, which ss -p prints, so that it looks like any PID. (The cgroup, whose
                    # name a user can choose too, comes after the owner.)
                    listener=$(ss -N "$name" -Hltne 'src = 127.0.0.1:1080' 2>/dev/null) || listener=''
                    if [[ ${listener%%cgroup:*} == *" uid:$nobody "* ]]; then
                        exec nsenter --net="/run/netns/$name" -- "${drop[@]}" "$proxyd_bin" --exit-idle-time=5min 127.0.0.1:1080
                    fi
                    kill -0 "$pid" 2>/dev/null || break
                    sleep 0.1
                done
                kill -TERM "$pid" 2>/dev/null || true
                wait "$pid" 2>/dev/null || true
                warn "microsocks did not start listening in $name (is port 1080 there taken?) – closing connections"
            fi
            rm -f "$marker"
            start_reaper "$name"
        else
            unlock
            warn "$err – closing connections"
        fi
    fi
    # 30 s at most: a program that tries again and again would keep it from ever trying the tunnel again
    ( exec 3>&-; sleep 30; kill "$$" ) &
    exec "${drop[@]}" "$proxyd_bin" --exit-idle-time=10s "$run_dir/no-tunnel.sock"
}

