#!/bin/bash
# nslanes VM test of WireGuard tunnels (Debian, Ubuntu): a local WireGuard server in the VM's main network,
# tunnel "test" through it; proxy, -4/-6, pause, a namespace and interface of the same name, leftovers
# shellcheck disable=SC1091    # /etc/os-release of the VM
exec > /dev/ttyS1 2>&1
echo "=== NSLANES-TEST START $(. /etc/os-release; echo "$PRETTY_NAME") $(uname -r) util-linux $(setpriv --version | awk '{print $NF}')"
export SYSTEMD_PAGER="" PAGER=cat
r() { echo "--- $*"; "$@"; echo "[rc=$?]"; }
export DEBIAN_FRONTEND=noninteractive
apt-get -qq update >/dev/null && apt-get -qq install -y wireguard-tools microsocks nftables make curl python3 sudo >/dev/null 2>&1; echo "apt rc=$?"
useradd -m -s /bin/bash tester
mkdir -p /root/src && tar xf /root/nslanes.tar -C /root/src && cd /root/src || exit 1
r make -s install VERSION=0.0.0-vmtest
usermod -aG nslanes tester
cd /root || exit 1
wg genkey >s.key; wg genkey >c.key
ip link add wgsrv type wireguard
wg set wgsrv listen-port 51820 private-key s.key peer "$(wg pubkey <c.key)" allowed-ips 10.99.0.2/32,fd99::2/128
ip addr add 10.99.0.1/24 dev wgsrv; ip addr add fd99::1/64 dev wgsrv; ip link set wgsrv up
sysctl -qw net.ipv4.ip_forward=1
nft add table ip nat; nft 'add chain ip nat post { type nat hook postrouting priority 100; }'; nft add rule ip nat post ip saddr 10.99.0.0/24 masquerade
cat >/etc/nslanes/tunnels/test.conf <<EOF
[Interface]
PrivateKey = $(cat c.key)
Address = 10.99.0.2/32, fd99::2/128
DNS = 10.0.2.3, fd99::1
[Peer]
PublicKey = $(wg pubkey <s.key)
Endpoint = 127.0.0.1:51820
AllowedIPs = 0.0.0.0/0, ::/0
EOF
chmod 600 /etc/nslanes/tunnels/test.conf
(cd /tmp && setsid python3 -m http.server --bind :: 8000 >/dev/null 2>&1 &)
sleep 1
T() { echo "--- tester: $1"; su - tester -c "$1"; echo "[rc=$?]"; }
T 'nslanes --version'
T 'nslanes'
T 'nslanes test ip -br addr'
T 'nslanes test curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://10.99.0.1:8000/'
T 'nslanes test curl -s -m 10 -o /dev/null -w "%{http_code}\n" https://deb.debian.org/'
T 'nslanes -4 test curl -s -m 5 -o /dev/null -w "%{http_code}\n" "http://[fd99::1]:8000/"'
T 'nslanes -6 test curl -s -m 5 -o /dev/null -w "%{http_code}\n" "http://[fd99::1]:8000/"'
T 'nslanes -6 test curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://10.99.0.1:8000/'
sleep 5; r systemctl is-active nslanes@test
T 'nslanes --proxy test on'
r curl -s -m 10 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/
T 'nslanes test timeout 12 python3 -m http.server --bind 127.0.0.1 18080 >/dev/null 2>&1 & sleep 2; curl -s -m 5 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://127.0.0.1:18080/; echo "proxy->tunnel localhost rc=$?"; curl -s -m 5 -o /dev/null -w "%{http_code} %{time_total}s\n" -x socks5h://127.0.0.1:1081 "http://[::1]:18080/"; echo "proxy->tunnel ::1 rc=$?"; wait'
T 'nslanes --proxy'
T 'nslanes test sh -c "sleep 4; curl -s -m 3 -o /dev/null http://10.99.0.1:8000/; echo after-stop curl rc=\$?" & sleep 1; sudo -n /usr/local/libexec/nslanes-helper stop test; wait'
T 'sudo -n /usr/local/libexec/nslanes-helper up test'
echo '##### pause: stop keeps the proxy port, closes connections'
T 'nslanes --proxy'
r ss -Hltn 'sport = :1081'
r curl -s -m 10 -o /dev/null -w "%{http_code} %{time_total}\n" -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/
T 'sudo -n /usr/local/libexec/nslanes-helper start test'
T 'nslanes --proxy'
r curl -s -m 10 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/
echo '##### hijack: a program in the tunnel holds 1080 first'
r systemctl stop nslanes-proxy@test.service
T 'nslanes test timeout 15 python3 -c "import socket,time; s=socket.socket(); s.bind((\"127.0.0.1\",1080)); s.listen(); time.sleep(15)" & sleep 2; curl -s -m 5 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/; echo "hijack curl rc=$?"; wait'
r journalctl -b --no-pager -o cat -u nslanes-proxy@test.service -g 'did not start'
sleep 11
r curl -s -m 10 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/
echo '##### umask'
T 'umask 077; nslanes test sh -c umask'
echo '##### foreign namespace and interface of the same name'
cp /etc/nslanes/tunnels/test.conf /etc/nslanes/tunnels/clash.conf
ip netns add clash
T 'nslanes clash true'
T 'sudo -n /usr/local/libexec/nslanes-helper stop clash'
r ip netns list
ip netns delete clash
ip link add wg-clash type dummy
T 'nslanes clash true'
r ip -br link show wg-clash
ip link delete wg-clash
rm /etc/nslanes/tunnels/clash.conf
echo '##### leftover of a killed run of nslanes is cleaned up'
systemctl stop nslanes@test; ip netns add test; touch /run/nslanes/owned/test
T 'nslanes test true'
r ls /run/nslanes/owned /run/nslanes/paused
echo '##### Makefile refuses a helper under a user-writable directory'
r make -s -C /root/src install VERSION=0.0.0-vmtest LIBEXECDIR=/home/tester/libexec
r test -e /home/tester/libexec
T 'nslanes --proxy test off'
r systemctl --failed --no-legend
r dpkg-query -W microsocks
r journalctl -b --no-pager -o cat -p warning -u 'nslanes*' 
echo "=== NSLANES-TEST END"
