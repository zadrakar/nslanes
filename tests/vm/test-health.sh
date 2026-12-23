#!/bin/bash
# nslanes VM test of the tunnels' health (/run/nslanes/health) and of resolving a WireGuard endpoint again: servers in
# the VM's main network, each scenario that blocks traffic with a server interface and port of its own. The tunnels are
# permanent: an on-demand one goes down when nothing runs in it. The waits run side by side, about 10 minutes.
# shellcheck disable=SC1091    # /etc/os-release of the VM
exec > >(exec cat >/dev/ttyS1) 2>&1
echo "=== NSLANES-TEST START $(. /etc/os-release; echo "$PRETTY_NAME") $(uname -r)"
mkdir -p /root/src && tar xf /root/nslanes.tar -C /root/src || exit 1
. /root/src/tests/vm/lib.sh || exit 1
selinux_info
H=/usr/local/libexec/nslanes-helper h=/run/nslanes/health
pkgs wireguard-tools openvpn openssl nftables make curl python3 sudo openssh-server
add_tester
cd /root/src || exit 1
expect 'make install' 'installed nslanes 0.0.0-vmtest.*rc=0' -- make -s install VERSION=0.0.0-vmtest
usermod -aG nslanes tester
useradd -m outsider
cd /root || exit 1
hstate() { sed -n 's/^state=//p' "$h/$1" 2>/dev/null; }
state_is() { [[ $(hstate "$1") == "$2" ]]; }
handshake() { sed -n 's/^handshake=//p' "$h/$1"; }
# reaches NAME TUNNEL STATE SECONDS
reaches() {
    wait_for "$4" state_is "$2" "$3"
    expect "$1" "state=$3"$'\n' -- cat "$h/$2"
}
block() { nft add rule inet block in "$@" drop; }
nft add table inet block; nft 'add chain inet block in { type filter hook input priority -10; }'

wg_server srv 51820 10.99.0; wg_server srvidle 51821 10.99.1; wg_server srvkeep 51824 10.99.4; wg_server srvmove 51825 10.99.5
echo '127.0.0.1 vpn.nslanes.test
203.0.113.1 dead.nslanes.test' >>/etc/hosts
wg_tunnel plain srv 127.0.0.1:51820 10.99.0.2
wg_tunnel half  srv 127.0.0.1:51820 10.99.0.3 '0.0.0.0/1, 128.0.0.0/1'
wg_tunnel two   srv 127.0.0.1:51820 10.99.0.4 10.99.0.0/24 '[Peer]' "PublicKey = $(wg genkey | wg pubkey)" \
    'Endpoint = 127.0.0.1:51823' 'AllowedIPs = 10.77.0.0/24'
wg_tunnel idle  srvidle 127.0.0.1:51821 10.99.1.2
wg_tunnel keep  srvkeep 127.0.0.1:51824 10.99.4.2 0.0.0.0/0 'PersistentKeepalive = 25'
wg_tunnel dead  srv dead.nslanes.test:51820 10.99.0.5
wg_tunnel move  srvmove vpn.nslanes.test:51825 10.99.5.2
wg_tunnel wrong srv 127.0.0.1:51820 10.99.0.6
sed -i "s|^PublicKey = .*|PublicKey = $(wg genkey | wg pubkey)|" /etc/nslanes/tunnels/wrong.conf
# glibc may give ::1 too for a name that /etc/hosts has at 127.0.0.1
block ip daddr 127.0.0.1 udp dport 51825
block ip6 daddr ::1 udp dport 51825
start=$SECONDS
r "$H" enable idle
reaches 'an unused tunnel is ok at once (probed at start)' idle ok 6
idle0=$(handshake idle)
for t in plain half two keep dead move wrong; do r "$H" enable $t; done
# as at boot without a network: the name of the endpoint is not known yet
wg_tunnel late srv late.nslanes.test:51820 10.99.0.8
r systemctl enable -q nslanes@late
expect 'permanent: up without the address of its server' 'rc=0' -- timeout 30 systemctl start nslanes@late
wait_for 10 grep -q 'cannot be resolved' $h/late
expect 'and it says why it does not work' 'state=offline.*the name of the server cannot be resolved' -- cat $h/late
echo '127.0.0.1 late.nslanes.test' >>/etc/hosts
T 'nslanes plain ping -c 1 -W 2 10.99.0.1'
reaches 'ok after traffic' plain ok 5
reaches 'AllowedIPs in two halves' half ok 6
reaches 'PersistentKeepalive: ok' keep ok 10
expect 'PersistentKeepalive stays' '25' -- nsenter --net=/run/netns/keep wg show wg-keep persistent-keepalive
reaches 'a wrong key' wrong stale 32
reaches 'one of two peers is dead' two stale 32
expect 'the dead peer is named' 'detail=peer 2 of 2, 127\.0\.0\.1: no handshake' -- cat $h/two
reaches 'a server that does not answer' dead stale 32
expect_T 'the overview says it' 'dead +wg +no reply.*idle +wg +up' nslanes
expect 'systemctl status says it' 'no reply from the server' -- systemctl show -P StatusText nslanes@dead
expect 'the unit runs' 'running' -- systemctl show -P SubState nslanes@plain
expect 'PROGRAMS shows no watcher' '!(sleep|nslanes-helper)' -- ssh -i /root/.ssh/nslanes-vmtest -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null tester@127.0.0.1 nslanes

echo '##### the files are for the group only'
expect 'mode' '^640 root:nslanes' -- stat -c '%a %U:%G' $h/plain
expect 'directory' '^750 root:nslanes' -- stat -c '%a %U:%G' $h
expect 'not for others' 'Permission denied' -- setpriv --reuid=outsider --regid=outsider --init-groups cat $h/plain
expect_T 'for the group' 'state=ok' "cat $h/plain"

echo '##### the endpoint moves to another address; one whose name could not be resolved at first, as at boot, comes to life'
reaches 'blocked from the start' move stale 32
ip address add 127.0.0.2/8 dev lo    # otherwise the server answers from 127.0.0.1 and the client goes back there
sed -i 's/^127\.0\.0\.1 vpn\.nslanes\.test/127.0.0.2 vpn.nslanes.test/' /etc/hosts
reaches 'resolved again' move ok 100
expect 'the journal says so' 'endpoint vpn\.nslanes\.test: [0-9.:]+ → 127\.0\.0\.2' -- journalctl -b --no-pager -o cat -u nslanes@move -g endpoint
reaches 'the name can be resolved later' late ok 15
expect 'the journal says so too' 'endpoint late\.nslanes\.test: [0-9.:]+' -- journalctl -b --no-pager -o cat -u nslanes@late -g endpoint
block udp dport 51824; keep_blocked=$SECONDS

echo '##### OpenVPN'
ovpn_pki
cat >/root/pki/server.conf <<'EOF2'
port 1194
proto udp
dev tunsrv
dev-type tun
ca /root/pki/ca.crt
cert /root/pki/server.crt
key /root/pki/server.key
dh none
tls-crypt /root/pki/tc.key
topology subnet
server 10.98.0.0 255.255.255.0
duplicate-cn
push "dhcp-option DNS 10.0.2.3"
keepalive 10 60
verb 3
writepid /root/server.pid
EOF2
ovpn_daemon /root/pki/server.conf /root/server.log
sleep 2
ovpn_tunnel() {    # ovpn_tunnel NAME LINE…
    local b
    {
        printf 'client\nproto udp\nremote 127.0.0.1 1194\nremote-cert-tls server\n'
        printf '%s\n' "${@:2}"
        for b in ca:ca.crt cert:client.crt key:client.key tls-crypt:tc.key; do
            printf '<%s>\n' "${b%%:*}"; cat "/root/pki/${b#*:}"; printf '</%s>\n' "${b%%:*}"
        done
    } >"/etc/nslanes/tunnels/$1.ovpn"
    chmod 600 "/etc/nslanes/tunnels/$1.ovpn"
}
ovpn_tunnel ov 'verb 3'
ovpn_tunnel ovquiet 'verb 0'
ovpn_tunnel ovmute 'mute 1' 'keepalive 10 60'
for t in ov ovquiet ovmute; do r "$H" enable $t; done
reaches 'OpenVPN: ok' ov ok 5
reaches 'OpenVPN with verb 0: ok' ovquiet ok 5
reaches 'OpenVPN with its own keepalive: ok' ovmute ok 5
ov_ready=$SECONDS

echo '##### no network: offline, no lookups; back: the server is judged again'
route=$(ip -4 route show default | head -n 1)
ip route del default
reaches 'offline' dead offline 65
n0=$(journalctl -b --no-pager -o cat -u nslanes@dead -g 'no answer' | wc -l)
sleep 65
expect 'still offline' 'state=offline' -- cat $h/dead
check 'no lookups while offline' test "$(journalctl -b --no-pager -o cat -u nslanes@dead -g 'no answer' | wc -l)" = "$n0"
# shellcheck disable=SC2086    # a route in words
ip route add $route
reaches 'back, the server still does not answer' dead stale 70

echo '##### the watcher ends or is killed'
main=$(systemctl show -P MainPID nslanes@plain)
r kill -TERM "$main"
sleep 2
expect 'TERM: the tunnel stays up' '^active' -- systemctl is-active nslanes@plain
expect_T 'TERM: and works' '1 received' 'nslanes plain ping -c 1 -W 2 10.99.0.1'
r kill -KILL "$(systemctl show -P MainPID nslanes@half)"
sleep 3
expect 'KILL: the unit fails' '^failed' -- systemctl is-active nslanes@half
expect 'KILL: the reason' 'ended unexpectedly' -- cat $h/half.failed
expect 'KILL: the tunnel is gone' '!half' -- ip netns list
T "sudo -n $H stop two"
expect 'stop: the file is gone' 'rc=1' -- test -e $h/two

echo '##### idle for more than three minutes: probed, still ok'
while (( SECONDS - start < 222 )); do sleep 1; done
expect 'idle: still ok' 'state=ok' -- cat $h/idle
check "idle: a newer handshake ($idle0 → $(handshake idle))" test "$(handshake idle)" -gt "$idle0"
block udp dport 51821; idle_blocked=$SECONDS
reaches 'PersistentKeepalive: blocked' keep stale $(( 305 - (SECONDS - keep_blocked) ))
expect 'PersistentKeepalive still stays' '25' -- nsenter --net=/run/netns/keep wg show wg-keep persistent-keepalive

echo '##### OpenVPN: silent for three minutes, then the server ends'
while (( SECONDS - ov_ready < 185 )); do sleep 1; done
expect 'OpenVPN idle: still ok' 'state=ok' -- cat $h/ov
check 'OpenVPN idle: the file is kept fresh' test $(( $(date +%s) - $(stat -c %Y $h/ov) )) -le 32
while (( $(date +%s) - $(stat -c %Y $h/plain) <= 92 )); do sleep 1; done
expect_T 'the file of the ended watcher is old: up, not a word more' 'plain +wg +up' nslanes
check 'and it is old' test $(( $(date +%s) - $(stat -c %Y $h/plain) )) -gt 90
r kill -TERM "$(cat /root/server.pid)"
reaches 'OpenVPN: the server is gone' ov connecting 95
expect_T 'the overview says it' 'ov +ovpn +connecting' nslanes
reaches 'OpenVPN with mute 1: seen too' ovmute connecting 95
ovpn_daemon /root/pki/server.conf /root/server.log
reaches 'OpenVPN: connected again' ov ok 60
reaches 'idle: blocked' idle stale $(( 365 - (SECONDS - idle_blocked) ))
r cat $h/idle

echo '##### the clock is set back and forward: nothing is judged by it'
T "sudo -n $H stop plain"; r "$H" enable plain
reaches 'started again: ok' plain ok 6
r timedatectl set-ntp false
date -s '-2 hours' >/dev/null; sleep 34
expect 'clock set back: a dead server stays dead' 'state=stale' -- cat $h/dead
expect 'clock set back: a working one stays ok' 'state=ok' -- cat $h/plain
date -s '+2 hours' >/dev/null; sleep 34
expect 'clock set forward again' 'state=ok' -- cat $h/plain
expect 'and the endpoint was not touched' '!endpoint' -- journalctl -b --no-pager -o cat -u nslanes@plain

failed_units nslanes@half.service
r journalctl -b --no-pager -o cat -u 'nslanes@*' -g '^nslanes:'
denials
end_test
