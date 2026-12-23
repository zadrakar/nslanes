# --- locking, markers, watcher -------------------------------------------------------------------------------
prepare_run_dir() {
    install -d -m 0755 "$run_dir" "$paused_dir"
    install -d -m 0700 "$runs_dir" "$tmp_dir" "$owned_dir" "$ovpn_dir"
    install -d -m 0750 -g nslanes "$health_dir" 2>/dev/null || true    # without the group: no health, tunnels still work
}
# lock TUNNEL – one lock per tunnel, or per exclusive group: a start can take long (OpenVPN whose server does not
# answer: 90 s) and must not hold up the other tunnels. The files are in a root-only directory: anyone who can open one
# could hold the lock.
lock() {
    local key
    key=$(group_of "$1")
    prepare_run_dir
    exec {lock_fd}>"$runs_dir/.lock.${key:-$1}"
    flock "$lock_fd"
}
unlock() { exec {lock_fd}>&-; }
# shared_lock, shared_unlock – for what all tunnels share (the ports of the proxies, NetworkManager's list): only for a
# moment, and always after the tunnel's own lock, never the other way round
shared_lock()   { prepare_run_dir; exec {shared_fd}>"$runs_dir/.lock"; flock "$shared_fd"; }
shared_unlock() { exec {shared_fd}>&-; }

# Processes in the tunnel – not the tunnel's own (dhcpcd of a network port runs in it for the tunnel's life and
# would keep an on-demand tunnel up for ever)
has_pids() {
    local pid cg
    for pid in $(ip netns pids "$1" 2>/dev/null); do
        { cg=$(<"/proc/$pid/cgroup"); } 2>/dev/null || continue
        [[ $cg == *"::$(tunnel_cgroup "$1")" ]] || return 0
    done
    return 1
}

# Does a command run (or start) in the tunnel through the helper? Markers of ended processes are removed.
has_runs() {
    local m found=1
    for m in "$runs_dir/$1".*; do
        [[ -e $m ]] || continue
        if kill -0 "${m##*.}" 2>/dev/null; then
            found=0
        else
            rm -f "$m"
        fi
    done
    return "$found"
}

in_use() { has_pids "$1" || has_runs "$1"; }

# Watcher: takes an on-demand tunnel down once nothing runs in it. Looked at again with the lock held: meanwhile the
# tunnel may have become permanent. It stays while a command runs: the watcher that command starts at its end fails as
# long as this one is there.
on_demand_up() { systemctl -q is-active "nslanes@$1.service" && ! systemctl -q is-enabled "nslanes@$1.service" 2>/dev/null; }
reap() {
    while on_demand_up "$1"; do
        lock "$1"
        on_demand_up "$1" || return 0
        if ! in_use "$1"; then
            systemctl stop "nslanes@$1.service"
            return 0
        fi
        unlock
        sleep 3 || true    # killed alone: look again at once
    done
}

# The watcher as a unit of its own, so that the caller does not wait for it; when one already runs for the
# tunnel, systemd-run fails and the existing one is enough.
start_reaper() {
    systemctl -q is-enabled "nslanes@$1.service" 2>/dev/null && return 0
    systemctl -q is-active "nslanes@$1.service" || return 0
    systemd-run --quiet --collect --unit="nslanes-reap-$1" "$HELPER" reap "$1" 2>/dev/null || true
}

# bring_up TUNNEL [permanent] – with the lock held; on failure the reason is in $err and the status is 1.
# A running tunnel of the same exclusive group (also one that is just starting) goes down first unless something runs
# in it; with "permanent" the others of the group also stop being permanent (they would all start at boot).
# Interrupted while an on-demand tunnel starts (Ctrl+C), it takes the start back: systemd would go on with it, and
# nothing would watch the tunnel then. Uses the EXIT trap: callers set theirs afterwards.
starting=
bring_up() {
    local name=$1 permanent=${2:-} group other msg rc=0
    err=
    group=$(group_of "$name")
    if [[ -n $group ]]; then
        for other in $(tunnel_names); do
            [[ $other != "$name" && $other == "$group"-* ]] || continue
            [[ $(systemctl show -P ActiveState "nslanes@$other.service") != @(inactive|failed) ]] || continue
            if in_use "$other"; then
                err="tunnel $other is in use (programs or its proxy) and only one $group-* tunnel can run – end them first"
                return 1
            fi
            systemctl stop "nslanes@$other.service"
        done
    fi
    if ! systemctl -q is-active "nslanes@$name.service"; then
        if ! systemctl -q is-enabled "nslanes@$name.service" 2>/dev/null; then
            starting=$name
            trap 'systemctl stop --no-block "nslanes@$starting.service"' EXIT
        fi
        # systemctl's own "Job for … failed" is not shown: the reason follows below
        systemctl start "nslanes@$name.service" 2>/dev/null || rc=$?
        trap - EXIT
        if (( rc )); then
            # the reason, when the helper gave one in the unit
            msg=$(journalctl -q -o cat -n 5 -u "nslanes@$name.service" 2>/dev/null | sed -n 's/^nslanes: //p' | tail -n 1)
            err="tunnel $name failed to come up${msg:+: $msg} (journalctl -u nslanes@$name)"
            return 1
        fi
    fi
    if [[ -n $group && -n $permanent ]]; then    # only now: a refusal or a failure changes nothing
        for other in $(tunnel_names); do
            [[ $other != "$name" && $other == "$group"-* ]] || continue
            systemctl disable -q "nslanes@$other.service" 2>/dev/null || true
        done
    fi
}

