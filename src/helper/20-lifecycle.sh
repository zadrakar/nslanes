# --- locking, markers, watcher -------------------------------------------------------------------------------
prepare_run_dir() {
    install -d -m 0755 "$run_dir" "$paused_dir" "$held_dir"
    install -d -m 0700 "$runs_dir" "$tmp_dir" "$owned_dir" "$ovpn_dir"
    install -d -m 0750 -g nslanes "$health_dir" 2>/dev/null || true    # without the group: no health, tunnels still work
}
# lock TUNNEL – one lock per tunnel, or per exclusive group: a start can take long (OpenVPN whose server does not
# answer: 90 s) and must not hold up the other tunnels. The files are in a root-only directory: anyone who can open one
# could hold the lock. Whoever has it is done after the longest start (90 s); a caller that waits longer gives up.
# Ctrl+Z is ignored meanwhile, also by the commands it runs: a stopped helper would hold the lock until somebody
# continues it. And nothing is written to the caller, who may not read it (a full pipe, Ctrl+S in the terminal): standard
# error goes to a file without a name, and unlock passes on what is in there, however this process ends.
lock_fd='' shared_fd='' said_fd='' err_fd=''    # err_fd: the caller's standard error meanwhile
try_lock() {
    local key said=$runs_dir/.said.$BASHPID
    key=$(group_of "$1")
    prepare_run_dir
    trap '' TSTP
    exec {lock_fd}>"$runs_dir/.lock.${key:-$1}"
    flock -n "$lock_fd" || flock -w 1.5 "$lock_fd" || lock_wait "$1" ||
        { exec {lock_fd}>&-; lock_fd=''; trap - TSTP; return 1; }
    at_exit
    exec {err_fd}>&2 2>"$said"
    exec {said_fd}<"$said"
    rm -f "$said"
}
# at_exit [COMMAND] – what to do when this process ends, instead of trap … EXIT: the locks are let go of afterwards
exit_command=:
at_exit() { exit_command=${1:-:}; trap '"$exit_command" || true; unlock' EXIT; }
lock_wait() {
    [[ ! -t 2 ]] || warn "another nslanes command is busy with $1 or its group, waiting …"
    flock -w 120 "$lock_fd"
}
# lock_stopping TUNNEL – for stop: a start holds the lock until the server answers, and others may wait for it with the
# next one. They are ended instead of waited for.
lock_stopping() {
    # (the next start may cancel the stop: then the next look ends that one)
    end_start() {
        [[ $(systemctl show -P ActiveState "nslanes@$1.service") != activating ]] ||
            systemctl stop "nslanes@$1.service" 2>/dev/null || true
    }
    lock_wait() {
        local i
        for (( i = 0; i < 120; i++ )); do
            end_start "$1"
            ! flock -w 1 "$lock_fd" || return 0
        done
        return 1
    }
    end_start "$1"
    lock "$1"
}
lock() { try_lock "$1" || die "another nslanes command is still busy with $1 – try again later"; }
# unlock – both locks; without one it does nothing. Whether the caller can be told anything changes nothing else.
unlock() {
    [[ -n $lock_fd ]] || return 0
    shared_unlock
    exec {lock_fd}>&-
    lock_fd=''
    trap - TSTP
    [[ -n $err_fd ]] || return 0
    exec 2>&"$err_fd" {err_fd}>&-
    err_fd=''
    [[ ! -s /dev/fd/$said_fd ]] || cat <&"$said_fd" >&2 || true
    exec {said_fd}<&-
    said_fd=''
}
# shared_lock, shared_unlock – for what all tunnels share (the ports of the proxies, NetworkManager's list): only for a
# moment, and always after the tunnel's own lock, never the other way round
shared_lock()   { prepare_run_dir; exec {shared_fd}>"$runs_dir/.lock"
                  flock -w 120 "$shared_fd" || die "another nslanes command is still busy – try again later"; }
shared_unlock() { [[ -z $shared_fd ]] || { exec {shared_fd}>&-; shared_fd=''; }; }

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
            rm -f "$m" "$tmp_dir/${m##*/}.bpf"    # its filter too, when it was killed
        fi
    done
    return "$found"
}

in_use() { has_pids "$1" || has_runs "$1"; }

# Watcher: takes an on-demand tunnel down once nothing has run in it for idle_max seconds – not at once: the next command
# of a script would wait for a new start, and an OpenVPN server may refuse a client it has just seen leave. Looked at
# again with the lock held: meanwhile the tunnel may have become permanent or held. It stays while a command runs: the
# watcher that command starts at its end fails as long as this one is there.
idle_max=10
# (without NOTIFY_SOCKET: also called in the tunnel's unit, where systemctl would send messages systemd refuses)
is_permanent() { env -u NOTIFY_SOCKET systemctl -q is-enabled "nslanes@$1.service" 2>/dev/null; }
is_held()      { [[ -e $held_dir/$1 ]]; }
goes_down()    { systemctl -q is-active "nslanes@$1.service" && ! is_held "$1" && ! is_permanent "$1"; }
reap() {
    while goes_down "$1"; do
        if in_use "$1"; then
            used_now "$1"
        elif idle_long "$1" && try_lock "$1"; then
            goes_down "$1" || return 0
            if ! in_use "$1" && idle_long "$1"; then
                systemctl stop "nslanes@$1.service"
                return 0
            fi
            unlock
        fi
        sleep 2 || true    # killed alone: look again at once
    done
}
# when something last ran in the tunnel (uptime)
used_now() { uptime_now; echo "$up_now" >"$runs_dir/.used.$1"; }
idle_long() {
    local last=0
    ! read -r last <"$runs_dir/.used.$1" || true
    uptime_now
    (( up_now - ${last:-0} >= idle_max ))
} 2>/dev/null

# The watcher as a unit of its own, so that the caller does not wait for it; when one already runs for the
# tunnel, systemd-run fails and the existing one is enough.
start_reaper() {
    goes_down "$1" || return 0
    used_now "$1" || true    # a full /run, a limit of the caller: the watcher matters more
    systemd-run --quiet --collect --unit="nslanes-reap-$1" "$HELPER" reap "$1" 2>/dev/null || true
}
# watch_at_exit TUNNEL – however this process ends from here on, an on-demand tunnel has a watcher. Signals are ignored
# meanwhile, also by the commands it runs: Ctrl+C held down would end them.
watch_at_exit() { watched=$1; at_exit watch_now; }
watch_now() { trap '' INT TERM HUP; start_reaper "$watched"; }

# bring_up TUNNEL [permanent|proxy] – with the lock held; on failure the reason is in $err and the status is 1.
# A running tunnel of the same exclusive group (also one that is just starting) goes down first unless something runs
# in it; with "permanent" the others of the group also stop being permanent (they would all start at boot). For the
# proxy only an on-demand one goes down: a mere connection must not end what somebody has started by hand.
# Interrupted while an on-demand tunnel starts (Ctrl+C), it takes the start back: systemd would go on with it, and
# nothing would watch the tunnel then. Uses at_exit: callers set theirs afterwards.
err='' starting=''
take_back() { trap '' INT TERM HUP; systemctl stop --no-block "nslanes@$starting.service"; }
bring_up() {
    local name=$1 how=${2:-} group other rc=0 notice='' only
    err=
    group=$(group_of "$name")
    only="only one $group-* tunnel can run at a time"
    if [[ -n $group ]]; then
        # also one that still runs without its configuration
        for other in $( { tunnel_names; ip netns list 2>/dev/null | cut -d' ' -f1; } | sort -u); do
            [[ $other =~ $name_re && $other != "$name" && $other == "$group"-* ]] || continue
            [[ $(systemctl show -P ActiveState "nslanes@$other.service") != @(inactive|failed) ]] || continue
            if in_use "$other"; then
                err="$only, and $other is in use"
                ! systemctl -q is-active "nslanes-proxy@$other.service" || err+=" (its proxy)"
                err+=" – stop it first: nslanes --stop $other"
                return 1
            elif [[ $how == proxy ]] && { is_held "$other" || is_permanent "$other"; }; then
                err="$only, and $other is up"
                return 1
            fi
            systemctl stop "nslanes@$other.service"
            warn "$other went down: $only"
        done
    fi
    if ! systemctl -q is-active "nslanes@$name.service"; then
        if ! is_permanent "$name"; then
            starting=$name
            at_exit take_back
        fi
        if [[ -t ${err_fd:-2} ]]; then    # somebody waits: say for what (and what has been said until now)
            ( trap - EXIT; unlock; sleep 1.5; warn "starting $name …" ) &
            notice=$!
        fi
        # systemctl's own "Job for … failed" is not shown: the reason follows below
        systemctl start "nslanes@$name.service" 2>/dev/null || rc=$?
        (( rc )) || wait_connected "$name" || rc=1
        [[ -z $notice ]] || { kill "$notice" 2>/dev/null || true; }
        if (( rc )); then
            # systemctl may have failed alone, with the start going on. Not when it is down: a stop also reaches its
            # proxy (PartOf), which may be what calls this and has to go on, closing connections
            [[ $(systemctl show -P ActiveState "nslanes@$name.service") == @(inactive|failed|deactivating) ]] ||
                systemctl stop "nslanes@$name.service" 2>/dev/null || true
            at_exit
            err="$name did not start: $(reason_read "$name")"
            return 1
        fi
        watch_at_exit "$name"    # until the caller sets its own trap
    fi
    if [[ -n $group && $how == permanent ]]; then    # only now: a refusal or a failure changes nothing
        for other in $(tunnel_names); do
            [[ $other != "$name" && $other == "$group"-* ]] || continue
            ! is_permanent "$other" || warn "$other no longer starts at boot: $only"
            systemctl disable -q "nslanes@$other.service" 2>/dev/null || true
        done
    fi
}

# wait_connected TUNNEL – a permanent tunnel reports ready before it is connected (ready_early): whoever starts it for a
# program waits for the connection, 30 s at most. Status 1 when the tunnel has ended meanwhile (a refused password).
wait_connected() {
    local i
    is_permanent "$1" && [[ $(tunnel_type "$1") != wg ]] || return 0
    for (( i = 0; i < 60; i++ )); do
        systemctl -q is-active "nslanes@$1.service" || return 1
        health_get "$1"
        [[ $health_state != ok ]] || return 0
        sleep 0.5
    done
}
