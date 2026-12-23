# --- health --------------------------------------------------------------------------------------------------
# "up" says only that the unit is active. How the tunnel does is in $health_dir/TUNNEL, KEY=value lines that nslanes
# reads (the menu every 2 s: a file, because sudo would log every look):
#   state=     ok, starting, stale (the server does not answer), offline (no network), connecting (OpenVPN),
#              nolease, nocable (network ports)
#   since=     the state holds since (seconds since 1970)
#   detail=    one line in words
#   handshake= endpoint=   WireGuard, of the peer that does worst
# Members of the group only: it tells which provider a tunnel uses and when. The unit's main process touches the file
# at least every 30 s; an older file (90 s) means that nobody watches. dhcpcd's script and OpenVPN's up script write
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
health_touch() { [[ ! -e $health_dir/$1 ]] || touch "$health_dir/$1"; }

# has_route ADDRESS – whether the main network can send there (nothing is sent)
has_route() { ip route get "$1" >/dev/null 2>&1; }
has_default_route() { [[ -n $(ip -4 route show default 2>/dev/null; ip -6 route show default 2>/dev/null) ]]; }

