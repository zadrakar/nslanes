# shellcheck shell=bash
# lib.sh – sourced by the VM tests (from the unpacked working tree in /root/src): output helpers, packages of
# every distribution under test, and what SELinux or AppArmor denied.
export SYSTEMD_PAGER="" PAGER=cat DEBIAN_FRONTEND=noninteractive
r() { echo "--- $*"; "$@"; echo "[rc=$?]"; }
# T COMMAND – as the test user in a login of its own over ssh: with the context SELinux gives a user (su from a
# service would keep the service's, or be refused)
T() {
    echo "--- tester: $1"
    ssh -q -i /root/.ssh/nslanes-vmtest -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o LogLevel=ERROR tester@127.0.0.1 "bash -lc $(printf '%q' "$1")"
    echo "[rc=$?]"
}
# add_tester – the test user, who logs in with a key over ssh
add_tester() {
    useradd -m -s /bin/bash tester
    systemctl start sshd 2>/dev/null || systemctl start ssh
    mkdir -p /root/.ssh && ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/nslanes-vmtest
    install -d -m 700 -o tester -g tester /home/tester/.ssh
    install -m 600 -o tester -g tester /root/.ssh/nslanes-vmtest.pub /home/tester/.ssh/authorized_keys
    ! command -v restorecon >/dev/null || restorecon -R /home/tester/.ssh
}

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

# pkgs NAME… – install packages; the names are Debian's, translated where a distribution differs
pkgs() {
    local p rc out=() build='' cc=()
    command -v apt-get >/dev/null && apt-get -qq update >/dev/null    # the lists first: names are looked up
    for p; do
        case $p in
            microsocks) command -v apt-get >/dev/null || command -v pacman >/dev/null || { build=1 cc=(gcc make tar gzip); continue; } ;;
            dhcpcd)     command -v apt-get >/dev/null && { apt-cache show dhcpcd-base >/dev/null 2>&1 && p=dhcpcd-base || p=dhcpcd5; } ;;
            python3)    command -v pacman >/dev/null && p=python ;;
            openssh-server) command -v pacman >/dev/null && p=openssh ;;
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
    [[ -z $build ]] || build_microsocks || echo "MICROSOCKS NOT BUILT"
}

# pkgver NAME – the installed version
pkgver() {
    if command -v dpkg-query >/dev/null; then dpkg-query -W "$1"
    elif command -v pacman >/dev/null; then pacman -Q "$1" | cat    # pacman: no cursor codes
    elif [[ -x /usr/local/bin/$1 ]]; then echo "$1 $microsocks_version (built from source)"
    else rpm -q "$1"; fi 2>&1
}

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

# the last line: the pipe to the serial port gets a moment (systemd ends it with the test)
end_test() { echo "=== NSLANES-TEST END"; sleep 2; }

# the system's security modules and what they denied (SELinux: kernel log or auditd's; AppArmor: kernel log)
denials() {
    local se=''
    ! command -v getenforce >/dev/null || se="; SELinux $(getenforce)"
    echo "--- security modules: $(cat /sys/kernel/security/lsm 2>/dev/null)$se"
    { journalctl -b -k --no-pager -o cat -g 'avc: +denied|apparmor="DENIED"' 2>/dev/null
      grep -h 'avc: *denied' /var/log/audit/audit.log 2>/dev/null
    } | sed -E 's/audit\([0-9.:]+\): //; s/ (pid|ino|ses|auid)=[0-9]+//g' | sort | uniq -c | sort -rn | head -40
}
