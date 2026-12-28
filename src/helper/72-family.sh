# --- -4 / -6 -------------------------------------------------------------------------------------------------
# seccomp_filter 4|6 – classic BPF for setpriv --seccomp-filter: socket() of the other family fails with
# EAFNOSUPPORT, everything else is allowed. Little-endian struct sock_filter {u16 code; u8 jt, jf; u32 k}.
seccomp_filter() {
    local block arch nr
    if [[ $1 == 4 ]]; then block=10; else block=2; fi    # AF_INET6 / AF_INET
    case $(uname -m) in
        x86_64)  arch=0xC000003E nr=41 ;;                  # AUDIT_ARCH_X86_64, __NR_socket
        aarch64) arch=0xC00000B7 nr=198 ;;
        *)       return 1 ;;
    esac
    bpf 0x20 0 0 4                       # 0  load arch
    bpf 0x15 0 6 "$arch"                 # 1  another ABI → allow
    bpf 0x20 0 0 0                       # 2  load the syscall number
    bpf 0x15 1 0 "$nr"                   # 3  socket → 5
    bpf 0x15 0 3 $(( nr | 0x40000000 ))  # 4  socket of x32 → 5, anything else → allow
    bpf 0x20 0 0 16                      # 5  load the first argument (domain)
    bpf 0x15 0 1 "$block"                # 6  the other family → 7, else → allow
    bpf 0x06 0 0 $(( 0x50000 | 97 ))     # 7  SECCOMP_RET_ERRNO | EAFNOSUPPORT
    bpf 0x06 0 0 0x7FFF0000              # 8  SECCOMP_RET_ALLOW
}
bpf() {
    # shellcheck disable=SC2059    # the format is built here on purpose: the bytes as \xNN escapes
    printf "$(printf '\\x%02x' $(( $1 & 255 )) $(( $1 >> 8 & 255 )) "$2" "$3" \
        $(( $4 & 255 )) $(( $4 >> 8 & 255 )) $(( $4 >> 16 & 255 )) $(( $4 >> 24 & 255 )))"
}

# The self-test of -4/-6 in a throwaway namespace (nothing listens there), as nobody: the blocked family must
# fail with "Address family not supported", the allowed one get "Connection refused" (the filter loaded and
# does not block everything); and a file can be bind-mounted over /etc/resolv.conf, as run does.
# shellcheck disable=SC2016    # the inner script is expanded by the inner bash
selftest_inner='
    set -u
    f=$1 dir=$2
    ip link set lo up 2>/dev/null || { echo "cannot bring lo up in a test namespace"; exit 0; }
    mount --bind "$dir/resolv" /etc/resolv.conf 2>/dev/null ||
        { echo "cannot bind-mount a file over /etc/resolv.conf"; exit 0; }
    if [[ $f == 4 ]]; then blocked=::1 allowed=127.0.0.1 other=6; else blocked=127.0.0.1 allowed=::1 other=4; fi
    try() {
        setpriv --reuid=65534 --regid=65534 --clear-groups --no-new-privs --seccomp-filter "$dir/$f.bpf" \
            -- env -i LC_ALL=C PATH=/usr/bin:/bin bash -c "exec 3<>/dev/tcp/$1/1" 2>&1
    }
    out=$(try "$blocked")
    [[ $out == *"Address family not supported"* ]] ||
        { echo "the seccomp filter did not block IPv$other (${out:-connected})"; exit 0; }
    out=$(try "$allowed")
    [[ $out == *"Connection refused"* ]] ||
        { echo "IPv$f does not work under the seccomp filter (${out:-connected})"; exit 0; }
    echo ok
'
family_selftest() {
    local f=$1 dir out
    case $(uname -m) in
        x86_64|aarch64) ;;
        *) echo "the architecture $(uname -m) is not supported"; return 0 ;;
    esac
    [[ $(setpriv --help 2>&1) == *--seccomp-filter* ]] || { echo "setpriv has no --seccomp-filter (util-linux too old)"; return 0; }
    if [[ $f == 6 && ! -e /proc/net/if_inet6 ]]; then
        echo "the kernel has no IPv6"
        return 0
    fi
    dir=$(mktemp -d "$tmp_dir/selftest.XXXXXX") || { echo "no temporary directory in $tmp_dir"; return 0; }
    seccomp_filter "$f" >"$dir/$f.bpf"
    echo 'nameserver 127.0.0.1' >"$dir/resolv"
    chmod 755 "$dir"
    chmod 644 "$dir/$f.bpf" "$dir/resolv"
    out=$(unshare --net --mount --propagation private -- bash -c "$selftest_inner" selftest "$f" "$dir" 2>&1) ||
        out="cannot create a test namespace (${out:-unshare failed})"
    rm -rf "$dir"
    echo "${out:-no result}"
}

# family_status 4|6 – "ok" or the reason; when both work cached for the boot, recomputed when the helper, the kernel or
# util-linux change
family_status() {
    local cache=$run_dir/family-selftest key line tmp
    key="$VERSION $(uname -r) $(setpriv --version 2>/dev/null | awk '{print $NF}')"
    if [[ -f $cache ]] && read -r line <"$cache" && [[ $line == "$key" ]]; then
        sed -n "s/^$1 //p" "$cache"
        return 0
    fi
    prepare_run_dir
    tmp=$(mktemp "$tmp_dir/family.XXXXXX")    # two of them may run at once
    { echo "$key"; echo "4 $(family_selftest 4)"; echo "6 $(family_selftest 6)"; } >"$tmp"
    sed -n "s/^$1 //p" "$tmp"
    # only a success is kept: a failure may come from the limits (ulimit) of the one who asked
    if [[ $(grep -c '^[46] ok$' "$tmp") == 2 ]]; then
        chmod 0644 "$tmp"
        mv -f "$tmp" "$cache"
    else
        rm -f "$tmp"
    fi
}

