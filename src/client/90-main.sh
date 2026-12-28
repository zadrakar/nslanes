[[ ${BASH_SOURCE[0]} != "$0" ]] && return 0    # sourced by tests/menu/render.sh: only the functions

# --- main ----------------------------------------------------------------------------------------------------
# One block, read as a whole before it runs: bash reads a script as it goes, and what is in the file by the time a
# program in the tunnel ends may be another version.
{
(( $# )) || { if [[ -t 0 && -t 1 ]]; then menu; else overview; fi; exit 0; }
option=$1
case $option in
    --status|--list|--version) (( $# == 1 )) || usage "$option" ;;
esac
case $option in
    --status)    overview; exit 0 ;;
    --list)      load_tunnels; (( ! ${#tunnels[@]} )) || printf '%s\n' "${tunnels[@]}"; exit 0 ;;
    --version)   version_cmd; exit 0 ;;
    # exit alone passes on the status
    --start)     shift; start_cmd "$@"; exit ;;
    --stop)      shift; stop_cmd "$@"; exit ;;
    --permanent) shift; permanent_cmd "$@"; exit ;;
    --proxy)     shift; proxy_cmd "$@"; exit ;;
    --port)      shift; port_cmd "$@"; exit ;;
esac
family=
while [[ ${1:-} == -* ]]; do
    case $1 in
        -h|--help)  help; exit 0 ;;
        -4|--ipv4)  [[ $family != 6 ]] || die "either -4 or -6"; family=4 ;;
        -6|--ipv6)  [[ $family != 4 ]] || die "either -4 or -6"; family=6 ;;
        *)          die "unknown option $1 (nslanes --help)" ;;
    esac
    shift
done
if (( ! $# )); then
    load_tunnels
    (( ${#tunnels[@]} )) || die "$no_tunnels"
    die "which tunnel? (${tunnels[*]})"
fi
tunnel=$1
shift
if [[ ${1:-} == -* ]]; then
    [[ $1 != @(-4|-6|--ipv4|--ipv6) ]] || die "$1 goes before the tunnel: nslanes $1 $tunnel${2:+ $2 …}"
    die "options go before the tunnel, a command after it: $1 is not a command (nslanes --help)"
fi
check_helper
case $tunnel in
    start|stop|status|permanent|proxy|port|list|help|version)    # unless a tunnel is really called that
        load_tunnels
        [[ -n ${types[$tunnel]:-} ]] || die "unknown tunnel '$tunnel' – did you mean: nslanes --$tunnel${1:+ $*}" ;;
esac
inside=--inside
if (( ! $# )); then
    set -- "${SHELL:-/bin/bash}"
    inside=--inside-shell
fi
if [[ ${1##*/} == firefox ]]; then
    need_tunnel "$tunnel"    # before a profile is made
fi
type -P -- "$1" >/dev/null || die_with 127 "command not found: $1"
if [[ ${1##*/} == firefox ]]; then
    ff_prepare "${@:2}"
    set -- "$1" "${ff_add[@]}" "${@:2}"
fi
if [[ -t 2 ]]; then    # it runs, but does it work?
    load_health "$tunnel"
    case $health in stale|offline|connecting|nolease|nocable) echo "nslanes: $tunnel: $(printable "$health_detail")" >&2 ;; esac
fi

# ibus may listen on an abstract socket (Ubuntu 22.04, Mint 21), which belongs to a network namespace, unlike one with a
# file: from the tunnel it is out of reach, and GTK programs would drop every key. Its portal is on the session bus.
# (XDG_CACHE_HOME may be another one here than where ibus was started: a terminal from an AppImage changes it)
ibus_portal=
[[ -n ${IBUS_USE_PORTAL+set} ]] ||
    ! grep -qF -e " @${HOME:-}/.cache/ibus/dbus-" -e " @${XDG_CACHE_HOME:-${HOME:-}/.cache}/ibus/dbus-" \
        /proc/net/unix 2>/dev/null || ibus_portal=1

# The environment goes through a file: sudo would clear it, and in the arguments it would show up in ps.
# The inner step deletes the file right after reading it.
envfile=$(mktemp "$nsl_tmp/nslanes-env.XXXXXX")
errfile=
trap 'rm -f -- "$envfile" ${errfile:+"$errfile"}' EXIT
# no trap for INT: a program may handle Ctrl+C and go on, and its own exit status counts
trap 'exit 143' TERM
trap 'exit 129' HUP
{
    printf 'NSLANES_UMASK=%s\0' "$(umask)"    # the helper runs with 022
    env -0 | grep -azvE '^NSLANES_(IP|ERRFILE)=' || true
    [[ -z $ibus_portal ]] || printf 'IBUS_USE_PORTAL=1\0'
    printf 'NSLANES_TUNNEL=%s\0' "$tunnel"
    [[ -z $family ]] || printf 'NSLANES_IP=%s\0' "$family"
} >"$envfile"

rc=0
if [[ -t 2 ]]; then
    sudo -n "$helper" run ${family:+"-$family"} "$tunnel" "$self" "$inside" "$envfile" "$@" || rc=$?
else
    # standard error goes on as it comes; only its end is kept, for the notification
    errfile=$(mktemp "$nsl_tmp/nslanes-err.XXXXXX")
    exec {errpipe}> >(trap '' INT TERM HUP; exec tee >(exec tail -c 4096 >"$errfile") >&2)
    tee_pid=$!
    sudo -n "$helper" run ${family:+"-$family"} "$tunnel" "$self" "$inside" "$envfile" "$@" 2>&"$errpipe" || rc=$?
    exec {errpipe}>&-
    # its last lines – but do not wait for programs that stay behind in the background and hold it open
    for (( i = 0; i < 20; i++ )); do kill -0 "$tee_pid" 2>/dev/null || break; sleep 0.05; done
    if (( rc == 125 )) && [[ -e $envfile ]]; then    # the helper's own error (the program never started): notify too
        for (( i = 0; i < 20; i++ )); do [[ ! -s $errfile ]] || break; sleep 0.05; done
        msg=$(tail -n 1 -- "$errfile")
        notify "${msg#nslanes: }"
        exit 1
    fi
fi
exit "$rc"
}
