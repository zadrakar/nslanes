# shellcheck shell=bash
# lib.sh – sourced by the VM tests (from the unpacked working tree in /root/src): output helpers, packages of
# every distribution under test, and what SELinux or AppArmor denied.
export SYSTEMD_PAGER="" PAGER=cat DEBIAN_FRONTEND=noninteractive
r() { echo "--- $*"; "$@"; echo "[rc=$?]"; }
# as USER COMMAND – in a login of its own over ssh: with the context SELinux gives a user (su from a service would
# keep the service's, or be refused)
as() {
    ssh -q -i /root/.ssh/nslanes-vmtest -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o LogLevel=ERROR "$1@127.0.0.1" "bash -lc $(printf '%q' "$2")"
}
# T COMMAND – as the test user; O COMMAND – as "other", a second user (add_user other)
T() { echo "--- tester: $1"; as tester "$1"; echo "[rc=$?]"; }
O() { echo "--- other: $1"; as other "$1"; echo "[rc=$?]"; }

# --- verdicts: PASS, FAIL or WARN after the output, counted for end_test ---
passed=0 warned=0 failed_checks=()
verdict() {    # verdict PASS|FAIL|WARN NAME [TEXT]
    case $1 in
        PASS) passed=$(( passed + 1 )) ;;
        WARN) warned=$(( warned + 1 )) ;;
        FAIL) failed_checks+=("$2") ;;
    esac
    echo "$1 $2${3:+ ($3)}"
}
# judge BAD NAME PATTERN OUTPUT – the output (with [rc=N] at its end) must match the extended regular expression
# PATTERN, or must not when it starts with "!"; a dot matches the end of a line too
judge() {
    local re=${3#!} hit=0
    [[ ! $4 =~ $re ]] || hit=1
    if [[ $3 == '!'* ]]; then hit=$(( 1 - hit )); fi
    if (( hit )); then verdict PASS "$2"; else verdict "$1" "$2" "expected $3"; fi
}
# expect NAME PATTERN -- COMMAND… – like r, then the verdict; expect_T, expect_O NAME PATTERN COMMAND – like T, O.
# soft_…: only a warning, for what depends on the internet.
_expect() {
    local bad=$1 name=$2 pattern=$3 out; shift 3
    [[ $1 != -- ]] || shift
    out=$("$@" 2>&1)
    printf '%s\n' "$out"
    judge "$bad" "$name" "$pattern" "${out#*$'\n'}"    # without the line with the command
}
expect()        { local n=$1 p=$2; shift 3; _expect FAIL "$n" "$p" -- r "$@"; }
soft_expect()   { local n=$1 p=$2; shift 3; _expect WARN "$n" "$p" -- r "$@"; }
expect_T()      { _expect FAIL "$1" "$2" -- T "$3"; }
expect_O()      { _expect FAIL "$1" "$2" -- O "$3"; }
soft_expect_T() { _expect WARN "$1" "$2" -- T "$3"; }
# expect_family NAME PATTERN COMMAND – with -4/-6: PATTERN where the self-test passed, otherwise the refusal
families=
expect_family() {
    [[ -n $families ]] || families=$(/usr/local/libexec/nslanes-helper selftest)
    if [[ $families == *'-4: ok'*'-6: ok'* ]]; then expect_T "$@"
    else expect_T "$1 (refused: no -4/-6 here)" 'are not available on this system' "$3"; fi
}
# check NAME COMMAND… – PASS when the command succeeds; its status is passed on
check() {
    local name=$1; shift
    if "$@" >/dev/null 2>&1; then verdict PASS "$name"; else verdict FAIL "$name"; return 1; fi
}
# wait_for SECONDS COMMAND… – until the command succeeds; says how long it took
wait_for() {
    local max=$1 start=$SECONDS; shift
    until "$@" >/dev/null 2>&1; do
        (( SECONDS - start < max )) || { echo "not within ${max}s: $*"; return 1; }
        sleep 0.5
    done
    echo "after $(( SECONDS - start ))s: $*"
}
# is_down TUNNEL – its unit has ended (not only "not active": deactivating takes a moment)
is_down() { systemctl is-active "nslanes@$1" | grep -qxE 'inactive|failed'; }
# failed_units ALLOWED… – only these tunnels may have failed
failed_units() {
    local u bad=()
    r systemctl --failed --no-legend
    for u in $(systemctl --failed --no-legend --plain | grep '^nslanes' | awk '{ print $1 }'); do
        [[ " $* " == *" $u "* ]] || bad+=("$u")
    done
    if (( ${#bad[@]} )); then verdict FAIL "failed units" "not expected: ${bad[*]}"; else verdict PASS "failed units"; fi
}

# add_user NAME – who logs in with the test's key over ssh; add_tester – the test user, and the key
add_user() {
    useradd -m -s /bin/bash "$1"
    install -d -m 700 -o "$1" -g "$1" "/home/$1/.ssh"
    install -m 600 -o "$1" -g "$1" /root/.ssh/nslanes-vmtest.pub "/home/$1/.ssh/authorized_keys"
    ! command -v restorecon >/dev/null || restorecon -R "/home/$1/.ssh"
}
add_tester() {
    systemctl start sshd 2>/dev/null || systemctl start ssh
    mkdir -p /root/.ssh && ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/nslanes-vmtest
    add_user tester
}

# add_admin – "boss", an administrator (sudo without a password: there is no terminal) outside the group nslanes;
# B COMMAND – as boss over ssh, in ~/dl when it is there; adm COMMAND… – as root through boss' sudo: in the context
# SELinux gives an administrator, not in the test service's
add_admin() {
    add_user boss
    echo 'boss ALL=(ALL:ALL) NOPASSWD: ALL' >/etc/sudoers.d/60-boss
    chmod 440 /etc/sudoers.d/60-boss
}
as_boss() { as boss "$1"; }
B() { echo "--- boss: $1"; as_boss "[ ! -d ~/dl ] || cd ~/dl; $1"; echo "[rc=$?]"; }
expect_B() { _expect FAIL "$1" "$2" -- B "$3"; }
adm() { as_boss "sudo env PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin $(printf '%q ' "$@")"; }

# microsocks where the distribution has no package (Fedora, openSUSE): the release, checked, built in the VM
microsocks_version=1.0.5
microsocks_sha256=939d1851a18a4c03f3cc5c92ff7a50eaf045da7814764b4cb9e26921db15abc8
build_microsocks() {
    local t=/root/microsocks.tar.gz
    curl -sfL -m 60 -o "$t" "https://github.com/rofl0r/microsocks/archive/refs/tags/v$microsocks_version.tar.gz" &&
        echo "$microsocks_sha256  $t" | sha256sum -c --quiet &&
        tar xzf "$t" -C /root && make -s -C "/root/microsocks-$microsocks_version" >/dev/null 2>&1 &&
        install -m 0755 "/root/microsocks-$microsocks_version/microsocks" /usr/local/bin/microsocks &&
        echo "microsocks $microsocks_version built from source"
}

# pkgs NAME… – install packages (a second try after a while: mirrors); the names are Debian's, translated where a
# distribution differs
pkgs() {
    install_pkgs "$@" || { echo "packages: again in 20 s"; sleep 20; install_pkgs "$@"; } ||
        verdict FAIL "packages installed"
}
install_pkgs() {
    local p rc out=() build='' cc=()
    command -v apt-get >/dev/null && apt-get -qq update >/dev/null    # the lists first: names are looked up
    for p; do
        case $p in
            microsocks) command -v apt-get >/dev/null || command -v pacman >/dev/null || { build=1 cc=(gcc make tar gzip); continue; } ;;
            dhcpcd)     command -v apt-get >/dev/null && { apt-cache show dhcpcd-base >/dev/null 2>&1 && p=dhcpcd-base || p=dhcpcd5; } ;;
            python3)    command -v pacman >/dev/null && p=python ;;
            openssh-server) command -v pacman >/dev/null && p=openssh ;;
            dbus-user-session) command -v apt-get >/dev/null || continue ;;    # the others always have it
            ibus-gtk3)  ! command -v pacman >/dev/null || continue ;;          # a part of ibus
            xvfb)       if command -v pacman >/dev/null; then p=xorg-server-xvfb
                        elif ! command -v apt-get >/dev/null; then p=xorg-x11-server-Xvfb; fi ;;
            python3-gi) if command -v pacman >/dev/null; then p=python-gobject
                        elif command -v dnf >/dev/null; then p=python3-gobject
                        elif command -v zypper >/dev/null; then p=python3-gobject-Gdk; fi ;;
            gir1.2-gtk-3.0) if command -v zypper >/dev/null; then p=typelib-1_0-Gtk-3_0
                        elif ! command -v apt-get >/dev/null; then p=gtk3; fi ;;
        esac
        out+=("$p")
    done
    if command -v apt-get >/dev/null; then
        # no service may start from a package (Ubuntu 22.04's dhcpcd5 would take every network card)
        printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d; chmod 755 /usr/sbin/policy-rc.d
        apt-get -qq install -y "${out[@]}" >/dev/null 2>&1; rc=$?
        rm /usr/sbin/policy-rc.d
        systemctl disable -q dhcpcd.service 2>/dev/null || true
    elif command -v pacman >/dev/null; then
        # the whole system up to date (no partial upgrades), the kernel stays (the VM runs this one)
        pacman -Syu --noconfirm --needed --ignore linux "${out[@]}" >/dev/null 2>&1; rc=$?
    elif command -v dnf >/dev/null; then
        dnf -y -q install "${out[@]}" "${cc[@]}" >/dev/null 2>&1; rc=$?
    elif command -v zypper >/dev/null; then
        zypper -n -q --gpg-auto-import-keys install --no-recommends "${out[@]}" "${cc[@]}" >/dev/null 2>&1; rc=$?
    else
        echo "no known package manager"; rc=1
    fi
    echo "packages rc=$rc"
    [[ -z $build ]] || command -v microsocks >/dev/null || build_microsocks || { echo "MICROSOCKS NOT BUILT"; rc=1; }
    return "$rc"
}

# pkgver NAME – the installed version
pkgver() {
    if command -v dpkg-query >/dev/null; then dpkg-query -W "$1"
    elif command -v pacman >/dev/null; then pacman -Q "$1" | cat    # pacman: no cursor codes
    elif [[ -x /usr/local/bin/$1 ]]; then echo "$1 $microsocks_version (built from source)"
    else rpm -q "$1"; fi 2>&1
}

# --- servers ---
# wg_server NAME PORT NET – a WireGuard server NAME in the main network, NET.1 (its key in /root/NAME.key)
wg_server() {
    (umask 077; wg genkey >"/root/$1.key")
    ip link add "$1" type wireguard
    wg set "$1" listen-port "$2" private-key "/root/$1.key"
    ip address add "$3.1/24" dev "$1"
    ip link set "$1" up
}
# wg_tunnel TUNNEL SERVER ENDPOINT ADDRESS [ALLOWED [PEER-LINE…]] – a tunnel to it; the lines go into its [Peer]
wg_tunnel() {
    local t=$1 srv=$2 ep=$3 addr=$4 allowed=${5:-0.0.0.0/0} key
    shift $(( $# < 5 ? $# : 5 ))
    key=$(wg genkey)
    wg set "$srv" peer "$(wg pubkey <<<"$key")" allowed-ips "$addr/32"
    {
        printf '[Interface]\nPrivateKey = %s\nAddress = %s/32\nDNS = 10.0.2.3\n' "$key" "$addr"
        printf '[Peer]\nPublicKey = %s\nEndpoint = %s\nAllowedIPs = %s\n' "$(wg pubkey <"/root/$srv.key")" "$ep" "$allowed"
        (( ! $# )) || printf '%s\n' "$@"
    } >"/etc/nslanes/tunnels/$t.conf"
    chmod 600 "/etc/nslanes/tunnels/$t.conf"
}
# ovpn_pki – /root/pki with a CA, a server's and a client's certificate and a tls-crypt/tls-auth key, and
# /usr/local/bin/openvpn-testserver: the test's own servers run from a copy of openvpn under a plain label, because
# SELinux confines openvpn by the label of its binary (openvpn_t), and the servers' files in /root are not for it – the
# policy under test is the client's
ovpn_pki() {
    install -m 0755 "$(command -v openvpn)" /usr/local/bin/openvpn-testserver
    mkdir -p /root/pki
    (
        cd /root/pki || exit 1
        ec() { openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$1.key" -subj "/CN=$1" "${@:2}" 2>/dev/null; }
        sign() {    # sign NAME USE
            ec "$1" -out "$1.csr"
            openssl x509 -req -in "$1.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 2 -out "$1.crt" \
                -extfile <(printf 'extendedKeyUsage=%s\nkeyUsage=digitalSignature,keyAgreement\n' "$2") 2>/dev/null
        }
        ec ca -x509 -days 2 -out ca.crt
        sign server serverAuth
        sign client clientAuth
        timeout 20 openvpn-testserver --genkey secret tc.key
    )
}
# ovpn_daemon CONFIG LOG – cloud-init (Debian 13) runs the tests under a Type=notify unit: with NOTIFY_SOCKET set,
# OpenVPN built with systemd does not fork for --daemon and the script would hang here
ovpn_daemon() { env -u NOTIFY_SOCKET timeout 30 openvpn-testserver --config "$1" --daemon --log "$2" </dev/null; }

# SELinux: the test's own context, and the label of /sys underneath the mounted sysfs, where ip netns exec mounts
# the namespace's sysfs. Cloud images have a wrong one there (built without it, or relabelled while /sys was
# mounted): it is set to what the policy says, as on an installed system.
selinux_info() {
    local want
    command -v getenforce >/dev/null || return 0
    echo "SELinux $(getenforce); the test runs as $(id -Z)"
    want=$(matchpathcon -n /sys)
    mkdir -p /mnt/root && mount --bind / /mnt/root || return 0
    echo "/sys underneath: $(stat -c %C /mnt/root/sys)$(chcon "$want" /mnt/root/sys && echo ", set to $want")"
    umount /mnt/root
}

# the result for vmtest.sh, and the last line: the pipe to the serial port gets a moment (systemd ends it with the test)
end_test() {
    local n
    for n in "${failed_checks[@]}"; do echo "failed: $n"; done
    echo "=== NSLANES-TEST RESULT pass=$passed fail=${#failed_checks[@]} warn=$warned"
    echo "=== NSLANES-TEST END"
    sleep 2
}

# the system's security modules and what they denied (SELinux: kernel log or auditd's; AppArmor: kernel log)
denials() {
    local se='' list
    ! command -v getenforce >/dev/null || se="; SELinux $(getenforce)"
    echo "--- security modules: $(cat /sys/kernel/security/lsm 2>/dev/null)$se"
    list=$({ journalctl -b -k --no-pager -o cat -g 'avc: +denied|apparmor="DENIED"' 2>/dev/null
             grep -h 'avc: *denied' /var/log/audit/audit.log 2>/dev/null
           } | sed -E 's/audit\([0-9.:]+\): //; s/ (pid|ino|ses|auid)=[0-9]+//g' | sort | uniq -c | sort -rn | head -40)
    if [[ -z $list ]]; then
        verdict PASS "nothing denied"
    else
        echo "$list"
        # what the distribution's own services are denied is not ours
        if [[ $list =~ (nslanes|wireguard|openvpn|dhcpcd|microsocks|socket-proxyd|comm=\"(ip|wg|nft|bash|sh|setpriv|mount)\") ]]; then
            verdict FAIL "nothing denied"
        else
            verdict WARN "nothing denied" "not nslanes'"
        fi
    fi
}
