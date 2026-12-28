# --- nscd ----------------------------------------------------------------------------------------------------
# glibc asks a name service cache (nscd, unscd) through its socket before it looks at nsswitch.conf and resolv.conf, and
# a network namespace does not separate Unix sockets: names from the tunnel would be looked up in the main network.
# Programs get an empty directory over the socket's. Always, also when no nscd runs: one started later would appear in
# the tunnels otherwise – so the directory must exist.
nscd_dir=/run/nscd
nscd_prepare() {
    [[ -d $nscd_dir ]] && return 0
    install -d -m 0755 "$nscd_dir"
    ! command -v restorecon >/dev/null || restorecon "$nscd_dir" 2>/dev/null || true
}
# sh -c "$hide_sh" TUNNEL RESOLV "$keep_sh" COMMAND… – in the mount namespace ip netns exec made: hide the socket, put the
# file RESOLV (when not empty) over /etc/resolv.conf, leave the keeper behind and become COMMAND. Not without the tunnel's
# nsswitch.conf in place (another member stops and starts the tunnel just now): names would be asked outside.
# shellcheck disable=SC2016    # expanded by sh
hide_sh='[ ! -e /etc/nsswitch.conf ] || [ "/etc/netns/$0/nsswitch.conf" -ef /etc/nsswitch.conf ] ||
    { echo "nslanes: $0 is not ready (nsswitch.conf) – try again, or stop and start it" >&2; [ -z "$1" ] || rm -f "$1"; exit 125; }
    mount -t tmpfs -o mode=0755,size=4k,ro,nosuid,nodev,noexec nslanes /run/nscd &&
    { [ -z "$1" ] || mount --bind "$1" /etc/resolv.conf; } ||
    { echo "nslanes: cannot prepare the files of the tunnel (mount failed)" >&2; [ -z "$1" ] || rm -f "$1"; exit 125; }
    (setsid nsenter --net=/proc/1/ns/net sh -c "$2" "$0" "$$" "$1" </dev/null >/dev/null 2>&1 &)
    shift 2
    exec "$@"'
# The keeper: when a file in the main network's /etc is replaced (NetworkManager and systemd-resolved write resolv.conf
# as a new file and rename it), the kernel drops what is mounted over the old one, in every mount namespace. A running
# program would then see the main network's resolv.conf (its names stop resolving) or nsswitch.conf (names asked outside
# the tunnel). So as long as the program lives, whatever is gone is mounted again. As root in the mount namespace made
# for the program, which the program cannot change (one it makes itself is another one), and once the program has ended,
# as long as others it started live on there (a launcher that leaves its program behind); not a child of the program,
# which may wait for all of its children, and in the main network, so that it does not count as a program in the tunnel.
# shellcheck disable=SC2016    # expanded by sh
keep_sh='pid=$1 resolv=$2
    cd /
    mnt=$(readlink /proc/self/ns/mnt) net=$(readlink /proc/self/ns/net)
    left() {    # does anybody but this keeper, which is in the main network, live in this mount namespace
        for p in $(find /proc/[0-9]*/ns/mnt -maxdepth 0 -lname "mnt:*${mnt#mnt:?}" -printf "%h\n" 2>/dev/null); do
            n=$(readlink "$p/net") && [ "$n" != "$net" ] && return 0
        done
        return 1
    }
    while sleep 2 && { [ -d "/proc/$pid" ] || left; } && [ -e "/etc/netns/$0/resolv.conf" ]; do    # until either is gone
        for f in /etc/netns/"$0"/*; do
            to=/etc/${f##*/}
            [ -z "$resolv" ] || [ "$to" != /etc/resolv.conf ] || f=$resolv
            [ ! -e "$f" ] || [ ! -e "$to" ] || [ "$f" -ef "$to" ] || mount --bind "$f" "$to"
        done
        [ ! -S /run/nscd/socket ] || mount -t tmpfs -o mode=0755,size=4k,ro,nosuid,nodev,noexec nslanes /run/nscd
    done
    [ -z "$resolv" ] || rm -f "$resolv"'

