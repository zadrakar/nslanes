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
cd /root/src || exit 1
r make -s install VERSION=0.0.0-vmtest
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
T 'nslanes'

echo '##### case A: a device on the desk, in the subnet of the main network'
T 'nslanes bench sh -c "ip -br addr; ip route; cat /etc/resolv.conf"'
T 'nslanes bench curl -s -m 5 http://10.0.2.100/'
r curl -s -m 5 -o /dev/null -w '%{http_code}\n' http://10.0.2.100/
T 'nslanes bench curl -s -m 5 -o /dev/null -w "%{http_code}\n" https://deb.debian.org/'
echo '##### while a program runs: the port is not in the main network, another tunnel cannot take it'
T 'setsid nslanes bench sleep 30 >/dev/null 2>&1 </dev/null & sleep 3'
r ip -br link
T 'nslanes xy true'
echo '##### stop while the program still runs: the port comes back at once, down and without addresses'
echo '      (with a namespace called 1 next to it: the port must still go to the main network)'
r ip netns add 1
T "sudo -n $H stop bench"
r ip -br link show dev "$p2"
r ip -br addr show dev "$p2"
r ip -n 1 -br link
r ip netns delete 1

echo '##### case B: a network with DHCP (the same port by its MAC address)'
T 'time nslanes xy sh -c "ip -br addr; ip route; cat /etc/resolv.conf"'
T 'nslanes xy curl -s -m 10 -o /dev/null -w "%{http_code}\n" https://deb.debian.org/'
T 'nslanes xy curl -s -m 5 http://10.0.2.100/'
T 'nslanes -4 xy curl -s -m 10 -o /dev/null -w "%{http_code}\n" https://deb.debian.org/'
echo '##### on demand: down once nothing runs in it (its own dhcpcd does not count)'
for (( i = 0; i < 20; i++ )); do systemctl -q is-active nslanes@xy || break; sleep 1; done
r systemctl is-active nslanes@xy
r journalctl -b --no-pager -o cat -u nslanes@xy
r ls -A /run/dhcpcd
echo '##### proxy'
T 'nslanes --proxy xy on'
r curl -s -m 15 -x socks5h://127.0.0.1:1081 http://10.0.2.100/
r curl -s -m 15 -o /dev/null -w '%{http_code}\n' -x socks5h://127.0.0.1:1081 https://deb.debian.org/
T 'nslanes --proxy xy off'
echo '##### DHCP: stop while a program still runs: the port comes back at once'
T 'setsid nslanes xy sleep 15 >/dev/null 2>&1 </dev/null & sleep 10'
r ls /run/nslanes/tmp /run/nslanes/owned
T "sudo -n $H stop xy"
r ip -br link show dev "$p2"
r ip netns list
r ls /run/nslanes/tmp /run/nslanes/owned
r journalctl -b --no-pager -o cat -u nslanes@xy -n 12
sleep 8
echo '##### permanent, then dhcpcd killed alone: the unit fails, the port comes back'
T "sudo -n $H enable xy"
r systemctl show -P StatusText nslanes@xy
mp=$(systemctl show -P MainPID nslanes@xy); dh=$(pgrep -P "$mp" -x dhcpcd); echo "main=$mp dhcpcd=$dh"
r kill -TERM "$dh"
sleep 3
r systemctl is-active nslanes@xy
r journalctl -b --no-pager -o cat -u nslanes@xy -n 6
r ip -br link show dev "$p2"
T "sudo -n $H disable xy"
r pgrep -a dhcpcd

echo '##### no DHCP in the network: the start fails after 30 s, the port comes back'
T 'time nslanes nodhcp true'
r ip -br link show dev "$p3"

echo '##### refused'
T 'nslanes mainport true'
T 'nslanes gone true'
r ip link add dummy0 type dummy
r ip link add ghost0 address 02:00:00:00:00:99 type dummy
T 'nslanes virt true'
T 'nslanes ghost true'
r ip link delete dummy0
r ip link delete ghost0
r ip link add link "$p3" name "$p3.7" type vlan id 7
T 'nslanes nodhcp true'
r ip link delete "$p3.7"
if systemctl -q is-active systemd-networkd; then    # a port networkd manages
    printf '[Match]\nName=%s\n[Network]\nLinkLocalAddressing=no\n' "$p3" >/etc/systemd/network/04-nslanes-test.network
    networkctl reload; sleep 2
    r networkctl list --no-legend "$p3"
    T 'nslanes nodhcp true'
    rm /etc/systemd/network/04-nslanes-test.network; networkctl reload
fi
if systemctl -q is-active NetworkManager; then      # a port NetworkManager manages
    nm_ports 52:54:00:12:34:57
    r nmcli -t -f DEVICE,STATE device
    T 'nslanes nodhcp true'
    nm_ports 52:54:00:12:34:57 52:54:00:12:34:58
    ip address flush dev "$p3"; ip link set "$p3" down
fi
T 'nslanes badkey true'
r ip -br link

echo '##### a port shared with the main network (SHARE=yes, nslanes-helper port share|keep)'
printf 'DEVICE=%s\nADDRESS=10.0.2.49/24\n' "$p2" >$t/mark.link
printf '# shared with the main network\nDEVICE=%s\nDHCP=yes\n' "$p2" >$t/shared.link
chmod 600 $t/mark.link $t/shared.link
# where dhcp-check.py stops reading: from here on the main network's own DHCP client uses the port too
T 'nslanes mark curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://10.0.2.100/'
T "sudo -n $H port shared share"    # not in the group's rule: an administrator decides
T 'nslanes --port shared share'     # sudo asks for a password, there is no terminal
nm=
if systemctl -q is-active NetworkManager; then
    nm=1
    # a list of the administrator's own: nslanes' list adds to it (+=)
    printf '[keyfile]\nunmanaged-devices=interface-name:dummy7\n' >/etc/NetworkManager/conf.d/50-nslanes-test.conf
    nmcli -w 10 connection add type ethernet ifname "$p2" con-name nslanes-shared >/dev/null
else
    printf '[Match]\nName=%s\n[Network]\nDHCP=yes\n' "$p2" >/etc/systemd/network/04-nslanes-shared.network
fi
r "$H" port shared share
r cat $t/shared.link
if [[ -n $nm ]]; then
    r cat /etc/NetworkManager/conf.d/90-nslanes.conf
    r sh -c 'NetworkManager --print-config | grep unmanaged-devices'
else
    networkctl reload
fi
waitaddr() { local i; for (( i = 0; i < 40; i++ )); do [[ -z $(ip -4 -o address show dev "$1" scope global 2>/dev/null) ]] || break; sleep 0.5; done; }
waitaddr "$p2"
r ip -br address show dev "$p2"
T 'nslanes --port'
T 'nslanes xy true'                 # not shared: refused while the main network has the port
T 'nslanes shared sh -c "ip -br addr; ip route"'
T 'nslanes shared curl -s -m 5 http://10.0.2.100/'
T 'setsid nslanes shared sleep 20 >/dev/null 2>&1 </dev/null & sleep 8'
r ip -br address show dev "$p2"
r ip route show dev "$p2"
T "sudo -n $H stop shared"
waitaddr "$p2"
r ip -br address show dev "$p2"    # the main network has it again
[[ -z $nm ]] || r nmcli -t -f DEVICE,STATE,CONNECTION device
r "$H" port shared keep
r cat $t/shared.link
if [[ -n $nm ]]; then
    r cat /etc/NetworkManager/conf.d/90-nslanes.conf
    r nmcli -t -f DEVICE,STATE device
    r ip -br address show dev "$p2"
    T 'nslanes xy true'             # only for nslanes again
    sleep 3                         # until the watcher has taken xy down
    echo '[main]' >>/etc/NetworkManager/conf.d/90-nslanes.conf
    r "$H" port shared share        # more than nslanes' list in its file: refused, nothing changed
    r cat $t/shared.link
    nmcli connection delete nslanes-shared >/dev/null
    rm /etc/NetworkManager/conf.d/50-nslanes-test.conf
    nm_ports 52:54:00:12:34:57 52:54:00:12:34:58
else
    rm /etc/systemd/network/04-nslanes-shared.network
    networkctl reload; sleep 2
fi
ip address flush dev "$p2"; ip link set "$p2" down
T 'nslanes xy true'
r env NSLANES_LINK=xy reason=BOUND "$H"
echo 'touch /tmp/pwned-env' >/tmp/benv.sh
r env 'BASH_FUNC_systemctl%%=() { touch /tmp/pwned-func; }' BASH_ENV=/tmp/benv.sh NSLANES_LINK=xy reason=BOUND "$H"
r ls /tmp/pwned-func /tmp/pwned-env
T "NSLANES_LINK=xy reason=BOUND sudo -n $H"

echo '##### the main network is untouched'
[[ $(md5sum /etc/resolv.conf) == "$md5_before" ]] && echo "main resolv.conf unchanged" ||
    { echo "MAIN RESOLV.CONF CHANGED"; diff /root/resolv.before /etc/resolv.conf; }
[[ $(routes) == "$route_before" ]] && echo "main routes unchanged" || { echo "MAIN ROUTES CHANGED"; routes; }
[[ $(ls -A /var/lib/dhcpcd 2>&1) == "$lib_before" ]] && echo "/var/lib/dhcpcd unchanged ($lib_before)" || echo "/var/lib/dhcpcd CHANGED: $(ls -A /var/lib/dhcpcd)"
[[ $(</proc/sys/kernel/hostname) == "$host_before" ]] && echo "hostname unchanged" || echo "HOSTNAME CHANGED: $(</proc/sys/kernel/hostname)"
T 'nslanes'
r systemctl --failed --no-legend
r journalctl -b --no-pager -o cat -p warning -u 'nslanes*'
denials
end_test
