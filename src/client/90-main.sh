[[ ${BASH_SOURCE[0]} != "$0" ]] && return 0    # sourced by tests/menu/render.sh: only the functions

# --- main ----------------------------------------------------------------------------------------------------
# One block, read as a whole before it runs: bash reads a script as it goes, and what is in the file by the time a
# program in the tunnel ends may be another version.
{
(( $# )) || { if [[ -t 0 && -t 1 ]]; then menu; else overview; fi; exit 0; }
case $1 in
    --proxy)   shift; proxy_cmd "$@"; exit 0 ;;
    --port)    shift; port_cmd "$@"; exit 0 ;;
    --list)    list_tunnels; exit 0 ;;
    --version) version_cmd; exit 0 ;;
esac
family=
while [[ ${1:-} == -* ]]; do
    case $1 in
        -h|--help)  usage; exit 0 ;;
        -4|--ipv4)  family=4 ;;
        -6|--ipv6)  family=6 ;;
        *)          die "unknown option $1 (nslanes --help)" ;;
    esac
    shift
done
(( $# )) || die "which tunnel? (nslanes --help)"
tunnel=$1
shift
[[ ${1:-} != @(-4|-6|--ipv4|--ipv6) ]] || die "$1 goes before the tunnel: nslanes $1 $tunnel${2:+ $2 …}"
(( $# )) || set -- "${SHELL:-/bin/bash}"
check_helper

if [[ ${1##*/} == firefox ]]; then
    ff_prepare "${@:2}"
    set -- "$1" "${ff_add[@]}" "${@:2}"
fi

# The environment goes through a file: sudo would clear it, and in the arguments it would show up in ps.
# The inner step deletes the file right after reading it.
envfile=$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/nslanes-env.XXXXXX")
errfile=
trap 'rm -f -- "$envfile" ${errfile:+"$errfile"}' EXIT
# no trap for INT: a program may handle Ctrl+C and go on, and its own exit status counts
trap 'exit 143' TERM
trap 'exit 129' HUP
{
    printf 'NSLANES_UMASK=%s\0' "$(umask)"    # the helper runs with 022
    env -0 | grep -azv '^NSLANES_IP=' || true
    printf 'NSLANES_TUNNEL=%s\0' "$tunnel"
    [[ -z $family ]] || printf 'NSLANES_IP=%s\0' "$family"
} >"$envfile"

rc=0
if [[ -t 2 ]]; then
    sudo -n "$helper" run ${family:+"-$family"} "$tunnel" "$self" --inside "$envfile" "$@" || rc=$?
else
    # standard error goes on as it comes; only its end is kept, for the notification
    errfile=$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/nslanes-err.XXXXXX")
    exec {errpipe}> >(trap '' INT TERM HUP; exec tee >(exec tail -c 4096 >"$errfile") >&2)
    tee_pid=$!
    sudo -n "$helper" run ${family:+"-$family"} "$tunnel" "$self" --inside "$envfile" "$@" 2>&"$errpipe" || rc=$?
    exec {errpipe}>&-
    # its last lines – but do not wait for programs that stay behind in the background and hold it open
    for (( i = 0; i < 20; i++ )); do kill -0 "$tee_pid" 2>/dev/null || break; sleep 0.05; done
    if (( rc == 125 )) && [[ -e $envfile ]]; then    # the helper's own error (the program never started): notify too
        for (( i = 0; i < 20; i++ )); do [[ ! -s $errfile ]] || break; sleep 0.05; done
        msg=$(tail -n 1 -- "$errfile")
        notify-send -a nslanes -i dialog-error nslanes "${msg#nslanes: }" 2>/dev/null || true
        exit 1
    fi
fi
exit "$rc"
}
