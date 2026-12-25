#!/bin/bash
# nslanes VM test of network ports (TUNNEL.link). Needs two more network cards (run.sh link adds them):
#   52:54:00:12:34:57  qemu user networking in the same subnet as the main card (10.0.2.0/24) with DHCP, gateway
#                      and DNS, and a "device on the desk" at 10.0.2.100:80 (guestfwd → bench-http.sh) that the
#                      main network cannot reach
#   52:54:00:12:34:58  a hub port with nothing else on it: no DHCP
# shellcheck disable=SC1091    # /etc/os-release of the VM
# output through a pipe to the second serial port: programs SELinux confines may write into a pipe,
# not onto the port itself (the denial is not even logged)
exec > >(exec cat >/dev/ttyS1) 2>&1
echo "=== NSLANES-TEST START $(. /etc/os-release; echo "$PRETTY_NAME") $(uname -r)"
mkdir -p /root/src && tar xf /root/nslanes.tar -C /root/src || exit 1
. /root/src/tests/vm/lib.sh || exit 1
selinux_info
H=/usr/local/libexec/nslanes-helper
pkgs dhcpcd microsocks nftables make curl sudo openssh-server
echo "dhcpcd: $(dhcpcd --version | head -1); user: $(getent passwd dhcpcd)"
add_tester
add_admin
cd /root/src || exit 1
expect 'make install' 'installed nslanes 0.0.0-vmtest.*rc=0' -- make -s install VERSION=0.0.0-vmtest
usermod -aG nslanes tester
nic() { ip -o link | awk -v m="$1" '$0 ~ m { sub(":", "", $2); print $2 }'; }
p2=$(nic 52:54:00:12:34:57) p3=$(nic 52:54:00:12:34:58) main=$(ip route show default | awk '{ print $5; exit }')
echo "ports: p2=$p2 p3=$p3 main=$main"
# the ports belong to nslanes, as the README says (Arch's cloud image lets networkd take every en* by DHCP,
# NetworkManager takes every port anyway); what a manager did to them before is undone
nm_ports() {    # nm_ports MAC… – the ports NetworkManager leaves alone
    printf '[keyfile]\nunmanaged-devices=%s\n' "$(printf 'mac:%s;' "$@")" >/etc/NetworkManager/conf.d/90-nslanes.conf
    systemctl reload NetworkManager; sleep 3
}
if systemctl -q is-active systemd-networkd; then
    printf '[Match]\nMACAddress=52:54:00:12:34:57 52:54:00:12:34:58\n[Link]\nUnmanaged=yes\n' >/etc/systemd/network/05-nslanes-ports.network
    networkctl reload; sleep 2
    r networkctl list --no-legend
fi
if systemctl -q is-active NetworkManager; then
    nm_ports 52:54:00:12:34:57 52:54:00:12:34:58
    r nmcli -t -f DEVICE,STATE device
fi
for d in "$p2" "$p3"; do ip address flush dev "$d"; ip link set "$d" down; done
t=/etc/nslanes/tunnels
printf '# a device on the desk\nDEVICE=%s\nADDRESS=10.0.2.50/24\n' "$p2" >$t/bench.link
printf '# the same port by its MAC address, a colleague'"'"'s network\nMAC=52:54:00:12:34:57\nDHCP=yes\n' >$t/xy.link
printf 'DEVICE=%s\nDHCP=yes\n' "$p3" >$t/nodhcp.link
printf 'DEVICE=%s\nDHCP=yes\n' "$main" >$t/mainport.link
printf 'DEVICE=nosuch0\nDHCP=yes\n' >$t/gone.link
printf 'DEVICE=dummy0\nADDRESS=10.9.0.1/24\n' >$t/virt.link
printf 'MAC=02:00:00:00:00:99\nADDRESS=10.9.0.1/24\n' >$t/ghost.link
printf 'DEVICE=%s\nADDRESS=10.0.2.51/24\nCOLOUR=blue\n' "$p2" >$t/badkey.link
chmod 600 $t/*
cd /root || exit 1
routes() { { ip route; ip -6 route; } | sed 's/ expires [0-9]*sec//'; }
lib_before=$(ls -A /var/lib/dhcpcd 2>&1)
md5_before=$(md5sum /etc/resolv.conf) route_before=$(routes) host_before=$(</proc/sys/kernel/hostname)
cp /etc/resolv.conf /root/resolv.before

echo '##### overview'
expect_T 'overview' 'bench +port +down +on demand.*rc=0' 'nslanes'

echo '##### case A: a device on the desk, in the subnet of the main network'
expect_T 'static address' '10\.0\.2\.50/24.*rc=0' 'nslanes bench sh -c "ip -br addr; ip route; cat /etc/resolv.conf"'
expect_T 'the device on the desk' 'bench device.*rc=0' 'nslanes bench curl -s -m 5 http://10.0.2.100/'
expect 'the main network does not reach it' '000.*rc=[1-9]' -- curl -s -m 5 -o /dev/null -w '%{http_code}\n' http://10.0.2.100/
expect_T 'the tunnel does not reach the internet' '000.*rc=[1-9]' 'nslanes bench curl -s -m 5 -o /dev/null -w "%{http_code}\n" https://deb.debian.org/'
echo '##### while a program runs: the port is not in the main network, another tunnel cannot take it'
T 'setsid nslanes bench sleep 30 >/dev/null 2>&1 </dev/null & sleep 3'
expect 'the port left the main network' "!$p2 " -- ip -br link
expect_T 'another tunnel cannot take the port' 'no network port with the MAC address.*rc=1' 'nslanes xy true'
echo '##### stop while the program still runs: the port comes back at once, down and without addresses'
echo '      (with a namespace called 1 next to it: the port must still go to the main network)'
r ip netns add 1
T "sudo -n $H stop bench"
expect 'stop: the port is back' 'DOWN.*52:54:00:12:34:57.*rc=0' -- ip -br link show dev "$p2"
expect 'stop: without addresses' '!10\.0\.2\.' -- ip -br addr show dev "$p2"
expect 'not in the namespace called 1' '!52:54' -- ip -n 1 -br link
r ip netns delete 1

echo '##### case B: a network with DHCP (the same port by its MAC address)'
expect_T 'DHCP: address, route, DNS' '10\.0\.2\.[0-9]+/24.*default via 10\.0\.2\.2.*nameserver 10\.0\.2\.3.*rc=0' 'time nslanes xy sh -c "ip -br addr; ip route; cat /etc/resolv.conf"'
soft_expect_T 'internet through the port' '200.*rc=0' 'nslanes xy curl -s -m 10 -o /dev/null -w "%{http_code}\n" https://deb.debian.org/'
expect_T 'DHCP: the device on the desk' 'bench device.*rc=0' 'nslanes xy curl -s -m 5 http://10.0.2.100/'
T 'nslanes -4 xy curl -s -m 10 -o /dev/null -w "%{http_code}\n" https://deb.debian.org/'
echo '##### on demand: down once nothing runs in it (its own dhcpcd does not count)'
wait_for 30 is_down xy
expect 'on demand: down with its dhcpcd' 'inactive' -- systemctl is-active nslanes@xy
r journalctl -b --no-pager -o cat -u nslanes@xy
r ls -A /run/dhcpcd
echo '##### proxy'
expect_T 'proxy on' '127\.0\.0\.1:1081.*rc=0' 'nslanes --proxy xy on'
expect 'through the proxy' 'bench device.*rc=0' -- curl -s -m 15 -x socks5h://127.0.0.1:1081 http://10.0.2.100/
r curl -s -m 15 -o /dev/null -w '%{http_code}\n' -x socks5h://127.0.0.1:1081 https://deb.debian.org/
expect_T 'proxy off' 'is off.*rc=0' 'nslanes --proxy xy off'
echo '##### DHCP: stop while a program still runs: the port comes back at once'
T 'setsid nslanes xy sleep 15 >/dev/null 2>&1 </dev/null & sleep 10'
r ls /run/nslanes/tmp /run/nslanes/owned
T "sudo -n $H stop xy"
expect 'DHCP: stop with a program, the port is back' 'DOWN.*52:54:00:12:34:57.*rc=0' -- ip -br link show dev "$p2"
r ip netns list
r ls /run/nslanes/tmp /run/nslanes/owned
r journalctl -b --no-pager -o cat -u nslanes@xy -n 12
sleep 8
echo '##### permanent, then dhcpcd killed alone: the unit fails, the port comes back'
T "sudo -n $H enable xy"
expect 'status: only the state' '^works' -- systemctl show -P StatusText nslanes@xy
echo '##### health: the cable (the port set down and up inside)'
hstate() { sed -n 's/^state=//p' "/run/nslanes/health/$1" 2>/dev/null; }
state_is() { [[ $(hstate "$1") == "$2" ]]; }
expect 'DHCP: ok with a lease' 'state=ok.*detail=lease 10\.0\.2\.' -- cat /run/nslanes/health/xy
nsenter --net=/run/netns/xy ip link set "$p2" down
wait_for 10 state_is xy nocable; sleep 5
expect 'DHCP: no cable, still after 5 s' 'state=nocable' -- cat /run/nslanes/health/xy
expect_T 'the overview says it' 'xy +port +no cable' 'nslanes'
nsenter --net=/run/netns/xy ip link set "$p2" up
wait_for 25 state_is xy ok
expect 'DHCP: ok again with the cable' 'state=ok' -- cat /run/nslanes/health/xy
mp=$(systemctl show -P MainPID nslanes@xy); dh=$(pgrep -P "$mp" -x dhcpcd); echo "main=$mp dhcpcd=$dh"
r kill -TERM "$dh"
sleep 3
expect 'dhcpcd killed: the unit fails' 'failed' -- systemctl is-active nslanes@xy
r journalctl -b --no-pager -o cat -u nslanes@xy -n 6
expect 'dhcpcd killed: the port is back' 'DOWN.*52:54:00:12:34:57.*rc=0' -- ip -br link show dev "$p2"
T "sudo -n $H disable xy"
expect 'no dhcpcd left' 'rc=1' -- pgrep -a dhcpcd

T "sudo -n $H enable bench"
expect 'static: ok' 'state=ok' -- cat /run/nslanes/health/bench
nsenter --net=/run/netns/bench ip link set "$p2" down
wait_for 15 state_is bench nocable
expect 'static: no cable' 'state=nocable' -- cat /run/nslanes/health/bench
nsenter --net=/run/netns/bench ip link set "$p2" up
wait_for 15 state_is bench ok
expect 'static: ok again' 'state=ok' -- cat /run/nslanes/health/bench
T "sudo -n $H disable bench"
T "sudo -n $H stop bench"

echo '##### no DHCP in the network: the start fails after 30 s, the port comes back'
expect_T 'no DHCP: refused after 30 s' 'no lease from a DHCP server.*real.*0m(29|3[0-4]).*rc=1' 'time nslanes nodhcp true'
expect 'no DHCP: the port is back' 'DOWN.*52:54:00:12:34:58.*rc=0' -- ip -br link show dev "$p3"
expect_T 'no DHCP: failed in the overview' 'nodhcp +port +failed' 'nslanes --status'
expect_T 'no DHCP: the reason is kept' 'no lease from a DHCP server.*rc=0' 'cat /run/nslanes/health/nodhcp.failed'
echo '##### a permanent one comes up without a lease, as at boot'
r systemctl enable -q nslanes@nodhcp
expect 'permanent: up at once' 'rc=0' -- timeout 15 systemctl start nslanes@nodhcp
wait_for 10 state_is nodhcp nolease
expect_T 'permanent: and says that it has no lease' 'nodhcp +port +no lease +permanent' 'nslanes --status'
T "sudo -n $H disable nodhcp"
T "sudo -n $H stop nodhcp"
expect 'permanent: the port is back' 'DOWN.*52:54:00:12:34:58.*rc=0' -- ip -br link show dev "$p3"

echo '##### refused'
expect_T "refused: the main network's port" 'is in use by the main network.*rc=1' 'nslanes mainport true'
expect_T 'refused: no such device' 'nosuch0 is not in the main network.*rc=1' 'nslanes gone true'
r ip link add dummy0 type dummy
r ip link add ghost0 address 02:00:00:00:00:99 type dummy
expect_T 'refused: a virtual device' 'a virtual device.*rc=1' 'nslanes virt true'
expect_T 'refused: the MAC address of a virtual device' 'no network port with the MAC address.*rc=1' 'nslanes ghost true'
r ip link delete dummy0
r ip link delete ghost0
r ip link add link "$p3" name "$p3.7" type vlan id 7
expect_T 'refused: a port with a VLAN' 'carries other network devices.*rc=1' 'nslanes nodhcp true'
r ip link delete "$p3.7"
if systemctl -q is-active systemd-networkd; then    # a port networkd manages
    printf '[Match]\nName=%s\n[Network]\nLinkLocalAddressing=no\n' "$p3" >/etc/systemd/network/04-nslanes-test.network
    networkctl reload; sleep 2
    r networkctl list --no-legend "$p3"
    expect_T 'refused: a port networkd manages' 'systemd-networkd manages.*rc=1' 'nslanes nodhcp true'
    rm /etc/systemd/network/04-nslanes-test.network; networkctl reload
fi
if systemctl -q is-active NetworkManager; then      # a port NetworkManager manages
    nm_ports 52:54:00:12:34:57
    r nmcli -t -f DEVICE,STATE device
    expect_T 'refused: a port NetworkManager manages' 'NetworkManager manages.*rc=1' 'nslanes nodhcp true'
    # connected, but without any address or route that would show that it is in use
    r nmcli -w 10 connection add type ethernet ifname "$p3" con-name nslanes-bare ipv4.method disabled ipv6.method disabled
    r nmcli -w 20 connection up nslanes-bare
    expect 'NetworkManager has connected the port' '^100' -- nmcli -g GENERAL.STATE device show "$p3"
    expect_T 'refused: a port NetworkManager has connected without an address' 'NetworkManager manages.*rc=1' 'nslanes nodhcp true'
    r nmcli connection delete nslanes-bare
    nm_ports 52:54:00:12:34:57 52:54:00:12:34:58
    ip address flush dev "$p3"; ip link set "$p3" down
fi
expect_T 'refused: an unknown key' 'unknown key COLOUR.*rc=1' 'nslanes badkey true'
r ip -br link

echo '##### a port shared with the main network (SHARE=yes, nslanes-helper port share|keep)'
printf 'DEVICE=%s\nADDRESS=10.0.2.49/24\n' "$p2" >$t/mark.link
printf '# shared with the main network\nDEVICE=%s\nDHCP=yes\n' "$p2" >$t/shared.link
chmod 600 $t/mark.link $t/shared.link
# where dhcp-check.py stops reading: from here on the main network's own DHCP client uses the port too
T 'nslanes mark curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://10.0.2.100/'
T "sudo -n $H stop mark"    # not only after 10 s
expect_T 'port is not for the group' 'password is required.*rc=1' "sudo -n $H port shared share"    # not in the group's rule: an administrator decides
expect_T '--port asks for a password' 'password is required.*rc=1' 'nslanes --port shared share'    # sudo asks for a password, there is no terminal
nm=
if systemctl -q is-active NetworkManager; then
    nm=1
    # a list of the administrator's own: nslanes' list adds to it (+=)
    printf '[keyfile]\nunmanaged-devices=interface-name:dummy7\n' >/etc/NetworkManager/conf.d/50-nslanes-test.conf
    nmcli -w 10 connection add type ethernet ifname "$p2" con-name nslanes-shared >/dev/null
else
    printf '[Match]\nName=%s\n[Network]\nDHCP=yes\n' "$p2" >/etc/systemd/network/04-nslanes-shared.network
fi
expect 'port share' 'is shared – SHARE=yes.*xy uses the same port.*rc=0' -- adm "$H" port shared share
expect 'SHARE=yes written' 'SHARE=yes' -- cat $t/shared.link
if [[ -n $nm ]]; then
    r cat /etc/NetworkManager/conf.d/90-nslanes.conf
    expect "other files' lists stay" 'dummy7.*52:54:00:12:34:58' -- sh -c 'NetworkManager --print-config | grep unmanaged-devices'
else
    networkctl reload
fi
waitaddr() { local i; for (( i = 0; i < 40; i++ )); do [[ -z $(ip -4 -o address show dev "$1" scope global 2>/dev/null) ]] || break; sleep 0.5; done; }
waitaddr "$p2"
expect 'shared: the main network uses the port' '10\.0\.2\.[0-9]+/24' -- ip -br address show dev "$p2"
expect_T '--port lists' 'shared +shared: the main network.*xy +only for nslanes' 'nslanes --port'
expect_T 'shared: a tunnel without SHARE refuses' 'is in use by the main network.*rc=1' 'nslanes xy true'    # not shared: refused while the main network has the port
T 'nslanes shared sh -c "ip -br addr; ip route"'
expect_T 'shared: the tunnel takes the port' 'bench device.*rc=0' 'nslanes shared curl -s -m 5 http://10.0.2.100/'
T 'setsid nslanes shared sleep 20 >/dev/null 2>&1 </dev/null & sleep 8'
expect 'shared: gone from the main network' 'does not exist.*rc=1' -- ip -br address show dev "$p2"
r ip route show dev "$p2"
T "sudo -n $H stop shared"
waitaddr "$p2"
expect 'shared: the main network has it again' '10\.0\.2\.[0-9]+/24' -- ip -br address show dev "$p2"    # the main network has it again
[[ -z $nm ]] || r nmcli -t -f DEVICE,STATE,CONNECTION device
expect 'port keep' 'for nslanes only – SHARE=no.*rc=0' -- adm "$H" port shared keep
expect 'SHARE=no written' 'SHARE=no' -- cat $t/shared.link
if [[ -n $nm ]]; then
    r cat /etc/NetworkManager/conf.d/90-nslanes.conf
    r nmcli -t -f DEVICE,STATE device
    r ip -br address show dev "$p2"
    T 'nslanes xy true'             # only for nslanes again
    T "sudo -n $H stop xy"          # not only after 10 s
    echo '[main]' >>/etc/NetworkManager/conf.d/90-nslanes.conf
    expect 'a file with more in it is refused' 'more than the list of ports.*rc=125' -- adm "$H" port shared share    # more than nslanes' list in its file: refused, nothing changed
    r cat $t/shared.link
    nmcli connection delete nslanes-shared >/dev/null
    rm /etc/NetworkManager/conf.d/50-nslanes-test.conf
    nm_ports 52:54:00:12:34:57 52:54:00:12:34:58
else
    rm /etc/systemd/network/04-nslanes-shared.network
    networkctl reload; sleep 2
fi
ip address flush dev "$p2"; ip link set "$p2" down
expect_T 'only for nslanes again' '\[rc=0' 'nslanes xy true'
expect "dhcpcd's script only from its unit" "only as dhcpcd's script.*rc=125" -- env NSLANES_LINK=xy reason=BOUND "$H"
echo 'touch /tmp/pwned-env' >/tmp/benv.sh
expect 'nothing from the environment' "only as dhcpcd's script.*rc=125" -- env 'BASH_FUNC_systemctl%%=() { touch /tmp/pwned-func; }' BASH_ENV=/tmp/benv.sh NSLANES_LINK=xy reason=BOUND "$H"
expect 'nothing from the environment ran' '!(^|[[:space:]])/tmp/pwned' -- ls /tmp/pwned-func /tmp/pwned-env
expect_T "dhcpcd's script is not for the group" 'password is required.*rc=1' "NSLANES_LINK=xy reason=BOUND sudo -n $H"

echo '##### the main network is untouched'
check 'main resolv.conf unchanged' test "$(md5sum /etc/resolv.conf)" = "$md5_before" || diff /root/resolv.before /etc/resolv.conf
check 'main routes unchanged' test "$(routes)" = "$route_before" || routes
check '/var/lib/dhcpcd unchanged' test "$(ls -A /var/lib/dhcpcd 2>&1)" = "$lib_before" || ls -A /var/lib/dhcpcd
check 'hostname unchanged' test "$(</proc/sys/kernel/hostname)" = "$host_before"
T 'nslanes'
failed_units nslanes@{badkey,ghost,gone,mainport,nodhcp,virt}.service
r journalctl -b --no-pager -o cat -p warning -u 'nslanes*'
denials
end_test
