# --- run -----------------------------------------------------------------------------------------------------
marker='' files=()
# shellcheck disable=SC2317,SC2329    # called by the trap in run_cmd
run_cleanup() {
    trap '' INT TERM HUP    # also for the commands below: Ctrl+C held down would end them, and nothing would watch the tunnel
    [[ -z $marker ]] || rm -f "$marker"
    (( ${#files[@]} == 0 )) || rm -f "${files[@]}"
    [[ -z ${run_name:-} ]] || start_reaper "$run_name"
}

run_cmd() {
    local family='' uid=${SUDO_UID:-} gid=${SUDO_GID:-} status resolv='' limit=() rc=0
    case ${1:-} in
        -4|-6) family=${1#-}; shift ;;
    esac
    (( $# >= 2 )) || die "usage: nslanes-helper run [-4|-6] TUNNEL COMMAND [ARGS...]"
    local name=$1
    shift
    check_name "$name"
    # never run anything as root
    [[ $uid =~ ^[1-9][0-9]*$ && $gid =~ ^[0-9]+$ ]] || die "run it through sudo as a normal user (the nslanes command)"
    if [[ -n $family ]]; then
        status=$(family_status "$family")
        [[ $status == ok ]] || die "-4/-6 are not available on this system: $status"
    fi

    lock "$name"
    check_name "$name"    # again: it may have been removed while this waited
    bring_up "$name" || die "$err"
    # The marker keeps the tunnel up even while the program is not in the namespace yet
    marker=$runs_dir/$name.$$
    : >"$marker"
    run_name=$name
    trap run_cleanup EXIT
    unlock
    start_reaper "$name"    # already now: this process may be killed

    if [[ -n $family ]]; then
        [[ -n $(ip -n "$name" -"$family" address show scope global) ]] || die "tunnel $name has no IPv$family address"
        files=("$tmp_dir/$name.$$.bpf")
        seccomp_filter "$family" >"${files[0]}"
        chmod 644 "${files[0]}"
        limit=(--no-new-privs --seccomp-filter "${files[0]}")
        # ip netns exec gives every run its own mount namespace with /etc/netns/TUNNEL/resolv.conf as
        # /etc/resolv.conf; this run gets a copy with only the servers of the family bound over it (glibc gives
        # up the whole lookup when it cannot open a socket to a server)
        if [[ -f /etc/netns/$name/resolv.conf ]]; then
            files+=("$tmp_dir/$name.$$.resolv")
            awk -v six=$(( family == 6 )) '
                $1 == "nameserver" { if (($2 ~ /:/) != six) next; n++ }
                { print }
                END { exit !n }' "/etc/netns/$name/resolv.conf" >"${files[1]}" ||
                die "tunnel $name has no IPv$family DNS server"
            chmod 644 "${files[1]}"
            resolv=${files[1]}
        fi
    fi

    # Ctrl+C and friends belong to the program; the helper only waits for it to end and cleans up
    trap ':' INT TERM HUP
    nscd_prepare
    [[ -z $resolv ]] || files=("${files[0]}")    # the keeper removes the other one, when nobody needs it any more
    # without bash's own message when a signal ends the program ("Terminated  ip netns exec …")
    {
        ip netns exec "$name" sh -c "$hide_sh" "$name" "$resolv" "$keep_sh" \
            setpriv --reuid="$uid" --regid="$gid" --init-groups --reset-env "${limit[@]}" -- "$@" 2>&3 3>&- || rc=$?
    } 3>&2 2>/dev/null
    exit "$rc"
}

