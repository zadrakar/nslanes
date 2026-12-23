# --- health --------------------------------------------------------------------------------------------------
# "up" says only that the unit is active. How the tunnel does is in $health_dir/TUNNEL, KEY=value lines that nslanes
# reads (the menu every 2 s: a file, because sudo would log every look):
#   state=     ok, starting, stale (the server does not answer), offline (no network), connecting (OpenVPN),
#              nolease, nocable (network ports)
#   since=     the state holds since (seconds since 1970)
#   detail=    one line in words
#   handshake= endpoint=   WireGuard, of the peer that does worst
# Members of the group only: it tells which provider a tunnel uses and when. The unit's main process touches the file
# well within 90 s; an older file means that nobody watches. dhcpcd's script and OpenVPN's up script write
# it too, so it is replaced only when something changes, never edited. systemctl status, which everybody can read, gets
# only the state.
# health_get TUNNEL – sets health_state, health_since from the file
health_state='' health_since=''
health_get() {
    local key value
    health_state='' health_since=''
    [[ -r $health_dir/$1 ]] || return 0
    while IFS='=' read -r key value; do
        case $key in state) health_state=$value ;; since) health_since=$value ;; esac
    done <"$health_dir/$1"
    [[ $health_since =~ ^[0-9]+$ ]] || health_since=$EPOCHSECONDS
}

# health_write TUNNEL STATE DETAIL [HANDSHAKE ENDPOINT]
health_write() {
    local name=$1 state=$2 detail since=$EPOCHSECONDS new tmp
    detail=$(printable "$3")
    [[ -d $health_dir ]] || return 0
    health_get "$name"
    [[ $health_state != "$state" ]] || since=$health_since
    new="state=$state"$'\n'"since=$since"$'\n'"detail=$detail"
    [[ -z ${4:-} ]] || new+=$'\n'"handshake=$4"
    [[ -z ${5:-} ]] || new+=$'\n'"endpoint=$(printable "$5")"
    if [[ -r $health_dir/$name && $(<"$health_dir/$name") == "$new" ]]; then
        touch "$health_dir/$name"
        return 0
    fi
    tmp=$(mktemp "$health_dir/.$name.XXXXXX") || return 0
    printf '%s\n' "$new" >"$tmp" && chgrp nslanes "$tmp" && chmod 0640 "$tmp" && mv -f "$tmp" "$health_dir/$name" ||
        rm -f "$tmp"
    local NOTIFY_SOCKET=${NOTIFY_SOCKET:-${NSLANES_NOTIFY_SOCKET:-}}
    [[ -z $NOTIFY_SOCKET ]] || NOTIFY_SOCKET=$NOTIFY_SOCKET systemd-notify --status="$(status_text "$state")" 2>/dev/null || true
}
# ready – the tunnel works: tells systemd, also from the scripts openvpn and dhcpcd run (again at every reconnect or new
# lease: harmless). ready_early TUNNEL – a permanent tunnel is up at once and connects when it can: at boot the network may
# come later than any timeout, and a failed unit would stay down. Its programs have no network until then.
ready() {
    local NOTIFY_SOCKET=${NOTIFY_SOCKET:-${NSLANES_NOTIFY_SOCKET:-}}
    [[ -z $NOTIFY_SOCKET ]] || NOTIFY_SOCKET=$NOTIFY_SOCKET systemd-notify --ready --status=works || true
}
ready_early() { ! is_permanent "$1" || systemd-notify --ready --status=connecting || true; }
status_text() {
    case $1 in
        ok)         echo "works" ;;
        starting)   echo "starting" ;;
        stale)      echo "no reply from the server" ;;
        offline)    echo "no network" ;;
        connecting) echo "connecting" ;;
        nolease)    echo "no lease" ;;
        nocable)    echo "no cable" ;;
    esac
}
# Why a tunnel is down although it should not be: $health_dir/TUNNEL.failed, one line, until its next start. What die says
# in the tunnel's unit; when systemd ended it, reason_by_result.
reason_write() {
    local file=$health_dir/$1.failed
    [[ -d $health_dir ]] || return 0
    (umask 027; printable "$2" >"$file") && chgrp nslanes "$file" 2>/dev/null || true
}
reason_read() {
    local reason=''
    [[ ! -r $health_dir/$1.failed ]] || reason=$(<"$health_dir/$1.failed")
    echo "${reason:-it was stopped meanwhile, or the reason is not known} – more: sudo journalctl -u nslanes@$1 -n 30"
}
# reason_by_result TUNNEL RESULT – in ExecStopPost, with systemd's word for how the unit ended
reason_by_result() {
    [[ $2 != success && ! -s $health_dir/$1.failed ]] || return 0
    case $2 in
        timeout) reason_write "$1" "$([[ $(tunnel_type "$1") == ovpn ]] && echo "the VPN server did not answer in time" || echo "it was not ready in time")" ;;
        *)       reason_write "$1" "it ended unexpectedly ($2)" ;;
    esac
}

health_touch() { [[ ! -e $health_dir/$1 ]] || touch "$health_dir/$1"; }

# has_route ADDRESS – whether the main network can send there (nothing is sent)
has_route() { ip route get "$1" >/dev/null 2>&1; }
has_default_route() { [[ -n $(ip -4 route show default 2>/dev/null; ip -6 route show default 2>/dev/null) ]]; }

