#!/bin/bash
# nslanes VM test of WireGuard tunnels: a local WireGuard server in the VM's main network,
# tunnel "test" through it; proxy, -4/-6, pause, a namespace and interface of the same name, leftovers; tunnel
# "wgx" with what providers' and wg-quick's configurations carry (PresharedKey, MTU, Endpoint by name, PostUp …);
# "held" started, stopped and made permanent with the options
# shellcheck disable=SC1091    # /etc/os-release of the VM
# output through a pipe to the second serial port: programs SELinux confines may write into a pipe,
# not onto the port itself (the denial is not even logged)
exec > >(exec cat >/dev/ttyS1) 2>&1
echo "=== NSLANES-TEST START $(. /etc/os-release; echo "$PRETTY_NAME") $(uname -r) util-linux $(setpriv --version | awk '{print $NF}')"
mkdir -p /root/src && tar xf /root/nslanes.tar -C /root/src || exit 1
. /root/src/tests/vm/lib.sh || exit 1
selinux_info
pkgs wireguard-tools microsocks nftables make curl python3 sudo openssh-server
add_tester
cd /root/src || exit 1
expect 'make install' 'installed nslanes 0.0.0-vmtest.*rc=0' -- make -s install VERSION=0.0.0-vmtest
usermod -aG nslanes tester
cd /root || exit 1
(umask 077; wg genkey >s.key; wg genkey >c.key)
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
expect_T 'versions' 'helper 0.0.0-vmtest api [0-9]+.*rc=0' 'nslanes --version'
expect_T 'overview: down' 'test +wg +down +on demand.*rc=0' 'nslanes'
expect_T 'addresses in the tunnel' 'wg-test .*10\.99\.0\.2/32 fd99::2/128.*rc=0' 'nslanes test ip -br addr'
expect_T 'through the tunnel' '200.*rc=0' 'nslanes test curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://10.99.0.1:8000/'
soft_expect_T 'internet through the tunnel' '200.*rc=0' 'nslanes test curl -s -m 10 -o /dev/null -w "%{http_code}\n" https://deb.debian.org/'
expect_family '-4 blocks IPv6' '000.*rc=[1-9]' 'nslanes -4 test curl -s -m 5 -o /dev/null -w "%{http_code}\n" "http://[fd99::1]:8000/"'
expect_family '-6 allows IPv6' '200.*rc=0' 'nslanes -6 test curl -s -m 5 -o /dev/null -w "%{http_code}\n" "http://[fd99::1]:8000/"'
expect_family '-6 blocks IPv4' '000.*rc=[1-9]' 'nslanes -6 test curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://10.99.0.1:8000/'
T 'nslanes test true'
sleep 4; expect 'on demand: still up a few seconds after the last program' '^active' -- systemctl is-active nslanes@test
wait_for 25 is_down test
expect 'on demand: down after the last program' '^inactive' -- systemctl is-active nslanes@test
expect_T 'a command that does not exist' 'command not found: nosuchcommand.*rc=127' 'nslanes test nosuchcommand'
expect 'does not start the tunnel' '^inactive' -- systemctl is-active nslanes@test
expect_T 'proxy on' 'socks5h://127\.0\.0\.1:1081.*rc=0' 'nslanes --proxy test on'
expect 'through the proxy' '200.*rc=0' -- curl -s -m 10 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/
expect_T 'the proxy does not reach localhost of the tunnel' 'localhost rc=97.*::1 rc=97' 'nslanes test timeout 12 python3 -m http.server --bind 127.0.0.1 18080 >/dev/null 2>&1 & sleep 2; curl -s -m 5 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://127.0.0.1:18080/; echo "proxy->tunnel localhost rc=$?"; curl -s -m 5 -o /dev/null -w "%{http_code} %{time_total}s\n" -x socks5h://127.0.0.1:1081 "http://[::1]:18080/"; echo "proxy->tunnel ::1 rc=$?"; wait'
expect_T 'proxy active' '1081  in use' 'nslanes --proxy'
expect_T 'stop: no network for its programs' 'after-stop curl rc=[1-9]' 'nslanes test sh -c "sleep 4; curl -s -m 3 -o /dev/null http://10.99.0.1:8000/; echo after-stop curl rc=\$?" & sleep 1; sudo -n /usr/local/libexec/nslanes-helper stop test; wait'
expect_T 'up is not for the group' 'password is required.*rc=1' 'sudo -n /usr/local/libexec/nslanes-helper up test'
echo '##### pause: stop keeps the proxy port, closes connections'
expect_T 'proxy paused' '1081  paused' 'nslanes --proxy'
expect 'the paused proxy keeps its port' 'LISTEN.*127\.0\.0\.1:1081' -- ss -Hltn 'sport = :1081'
expect 'the paused proxy closes connections' '000.*rc=[1-9]' -- curl -s -m 10 -o /dev/null -w "%{http_code} %{time_total}\n" -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/
expect_T 'start' '\[rc=0' 'sudo -n /usr/local/libexec/nslanes-helper start test'
expect_T 'proxy resumed' '1081  (listening|in use)' 'nslanes --proxy'
expect 'through the resumed proxy' '200.*rc=0' -- curl -s -m 10 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/
echo '##### many commands in a row with the proxy on: systemd must not refuse a start'
expect_T '8 short commands' 'all 8.*rc=0' 'for i in 1 2 3 4 5 6 7 8; do nslanes test true || exit 1; done; echo all 8'
expect_T '8 starts within seconds' 'all 8.*rc=0' 'for i in 1 2 3 4 5 6 7 8; do sudo -n /usr/local/libexec/nslanes-helper stop test && sudo -n /usr/local/libexec/nslanes-helper start test || exit 1; done; echo all 8'
expect 'the proxy still works' '200.*rc=0' -- curl -s -m 10 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/
echo '##### --start; a tunnel whose configuration is removed while it runs (both are looked at after the next section)'
cp -p s.key wgsrv.key    # where wg_tunnel looks for it
wg_tunnel held wgsrv 127.0.0.1:51820 10.99.0.8
expect_T '--start' 'held is up until you stop it.*rc=0' 'nslanes --start held'
held_at=$SECONDS
wg_tunnel gone wgsrv 127.0.0.1:51820 10.99.0.10
T 'setsid nslanes gone sleep 4 >/dev/null 2>&1 </dev/null & sleep 2'
expect 'it runs' '^active' -- systemctl is-active nslanes@gone
rm /etc/nslanes/tunnels/gone.conf
echo '##### hijack: a program in the tunnel holds 1080 first, with a name that looks like microsocks in the output of ss -p'
cat >/tmp/forge.py <<'EOF2'
import os, socket, time
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 1080))
s.listen()
s.setblocking(False)
name, got, end = "none", 0, time.time() + 12
while time.time() < end:
    for p in filter(str.isdigit, os.listdir("/proc")):
        try:
            args = open(f"/proc/{p}/cmdline", "rb").read().split(b"\0")
        except OSError:
            continue
        if b"microsocks" in args and b"1080" in args:
            name = f'",pid={p},'
            open("/proc/self/comm", "w").write(name)
    try:
        s.accept()
        got += 1
    except BlockingIOError:
        pass
print(f"named {name} accepted {got}")
EOF2
r systemctl stop nslanes-proxy@test.service
expect_T 'a program on port 1080 gets no connections' 'hijack curl rc=97.*accepted 0' 'nslanes test timeout 15 python3 /tmp/forge.py & sleep 2; curl -s -m 5 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/; echo "hijack curl rc=$?"; wait'
expect 'the proxy says why' 'did not start listening' -- journalctl -b --no-pager -o cat -u nslanes-proxy@test.service -g 'did not start'
sleep 11
expect 'the proxy works again' '200.*rc=0' -- curl -s -m 10 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/
echo '##### by hand, permanent, stop'
wait_for 25 is_down gone
expect 'without its configuration: down after its program' '^inactive' -- systemctl is-active nslanes@gone
expect 'and its namespace is gone' '!(^|[[:space:]])gone' -- ip netns list
while (( SECONDS - held_at < 16 )); do sleep 1; done
expect_T 'started by hand: up with nothing in it' 'held +wg +up +by hand' 'nslanes --status'
T 'setsid nslanes held sleep 300 >/dev/null 2>&1 </dev/null & sleep 2'
expect_T '--stop without a terminal ends nothing' 'in held runs: sleep.*--stop -y held.*rc=1' 'nslanes --stop held'
expect 'it is still up' '^active' -- systemctl is-active nslanes@held
expect_T '--permanent on' 'held is up and starts at every boot.*rc=0' 'nslanes --permanent held on'
expect 'permanent' '^enabled' -- systemctl is-enabled nslanes@held
expect_T '--permanent off' 'held no longer starts at boot; it stays up.*rc=0' 'nslanes --permanent held off'
expect 'not permanent' '^disabled' -- systemctl is-enabled nslanes@held
expect_T 'still up, by hand' 'held +wg +up +by hand .*sleep' 'nslanes --status'
expect_T '--stop -y' 'held is down.*rc=0' 'nslanes --stop -y held'
expect 'its program has ended' 'rc=1' -- pgrep -u tester -x sleep
expect 'it is down' '^inactive' -- systemctl is-active nslanes@held
T 'nslanes --start held'
rm /etc/nslanes/tunnels/held.conf
expect_T '--stop without its configuration' '\[rc=0' 'nslanes --stop held'
expect 'it is down too' '^inactive' -- systemctl is-active nslanes@held
echo '##### a mistyped key: refused, and shown nowhere'
wg_tunnel badkey wgsrv 127.0.0.1:51820 10.99.0.9
sed -i 's|^PrivateKey = .*|PrivateKey = NslanesTestSecret123|' /etc/nslanes/tunnels/badkey.conf
expect_T 'a mistyped key' 'badkey did not start.*wg refuses it.*rc=1' 'nslanes badkey true'
expect_T 'failed in the overview' 'badkey +wg +failed' 'nslanes --status'
expect 'the reason is kept, without the key' '^[^N]*wg refuses it[^N]*rc=0' -- cat /run/nslanes/health/badkey.failed
expect 'the key is not in the journal' '^0.\[rc' -- sh -c 'journalctl -b --no-pager -o cat | grep -c NslanesTestSecret'
echo '##### a proxy whose tunnel does not start: tried once, connections are closed, the port stays'
expect_T 'its proxy on' 'socks5h.*rc=0' 'nslanes --proxy badkey on'
bad_port=$(sed -n 's/^ListenStream=.*://p' '/etc/systemd/system/nslanes-proxy@badkey.socket.d/port.conf')
expect 'the connection is closed at once' '000 [0-4]\..*rc=[1-9]' -- curl -s -m 10 -o /dev/null -w "%{http_code} %{time_total}\n" -x "socks5h://127.0.0.1:$bad_port" http://10.99.0.1:8000/
sleep 1
expect 'one start only' '^1.\[rc' -- sh -c 'journalctl -b --no-pager -o cat -u nslanes-proxy@badkey.service | grep -c "^Start.*ed nslanes\|^Started"'
expect 'the reason in the journal' 'wg refuses it.*closing connections' -- journalctl -b --no-pager -o cat -u nslanes-proxy@badkey.service
expect_T 'its state' ':[0-9]+ no tunnel' 'nslanes --status'
expect_T 'its proxy off' 'is off.*rc=0' 'nslanes --proxy badkey off'
echo '##### another member of the group: only the subcommands of the sudoers rule, only tunnels that exist, nothing of the state'
add_user other; usermod -aG nslanes other
helper=/usr/local/libexec/nslanes-helper
for c in 'down test' 'ovpn-up test' 'link-hook test' 'proxy test' 'reap test' 'reap-start test' 'port test share'; do
    expect_O "not for the group: $c" 'password is required.*rc=1' "sudo -n $helper $c"
done
for n in ../../etc/x etc/passwd 'test;id' -4 ''; do
    expect_O "no tunnel: '$n'" 'unknown tunnel.*rc=125' "sudo -n $helper start $(printf '%q' "$n")"
    expect_O "no tunnel to run in: '$n'" '(unknown tunnel|usage: nslanes-helper run).*rc=125' "sudo -n $helper run $(printf '%q' "$n") true"
done
for d in /run/nslanes /run/nslanes/{runs,held,paused,owned,ovpn,tmp,health} /etc/nslanes /etc/nslanes/tunnels; do
    expect "$d is there" 'rc=0' -- test -d "$d"
    expect_O "$d is not writable" 'Permission denied.*rc=1' "touch $d/other"
done
# the tunnel's real key: found where it is, so that "not found" elsewhere means something
expect 'the key is in the configuration' '^1.\[rc=0' -- grep -cFf /root/c.key /etc/nslanes/tunnels/test.conf
expect_O 'which others cannot read' 'Permission denied' 'cat /etc/nslanes/tunnels/test.conf'
expect 'the state of the tunnel is there' 'state=' -- cat /run/nslanes/health/test
expect 'the key is not in it' '\[rc=1' -- grep -rFf /root/c.key /run/nslanes
expect 'nor in the journal' '^0.\[rc' -- sh -c 'journalctl -b --no-pager -o cat | grep -cFf /root/c.key'
echo '##### … stops a tunnel somebody uses: its programs have no network, not the main one'
# the server is in the main network too: a program that fell back to it would reach it
get='curl -s -m 3 -o /dev/null -w "%{http_code} " http://10.99.0.1:8000/'
T "setsid nslanes test sh -c '$get; sleep 6; $get; echo ended' >/tmp/other-stops.log 2>&1 </dev/null & sleep 3"
expect_O 'stop' 'programs that still run in test.*rc=0' "sudo -n $helper stop test"
sleep 5
expect 'before 200, after nothing' '^200 000 ended' -- cat /tmp/other-stops.log
echo '##### … and does not read what the helper says: nobody waits for that'
T "sudo -n $helper start test; setsid nslanes test sleep 60 >/dev/null 2>&1 </dev/null & sleep 2"
O "mkfifo /tmp/full; exec 7<>/tmp/full; timeout 1 head -c 1M /dev/zero >&7; sudo -n $helper stop test 2>/tmp/full 7>&- & sleep 25" >/tmp/other-full.log 2>&1 &
full_pid=$!
sleep 5
# shellcheck disable=SC2016    # expanded by sh
expect 'the helper cannot say it' 'pipe_write' -- sh -c 'for p in $(pgrep -f "^/bin/bash -p /usr/local/libexec/nslanes-helper stop test"); do for c in $p $(pgrep -P "$p"); do cat "/proc/$c/wchan"; echo; done; done'
expect_T 'the tunnel can be used meanwhile' '\[rc=0' 'timeout 15 nslanes test true'
wait "$full_pid"; r cat /tmp/other-full.log
expect 'the helper has ended with its caller' 'rc=1' -- pgrep -f '^/bin/bash -p /usr/local/libexec/nslanes-helper stop test'
pkill -u tester -x sleep
expect_T 'start again' '\[rc=0' "sudo -n $helper start test"
echo '##### the runtime directory of somebody else is not used'
expect_T 'after su' '^through.*rc=0' 'XDG_RUNTIME_DIR=/run/user/0 nslanes test echo through'
echo '##### umask'
expect_T 'umask kept' '0077' 'umask 077; nslanes test sh -c umask'
echo '##### foreign namespace and interface of the same name'
cp /etc/nslanes/tunnels/test.conf /etc/nslanes/tunnels/clash.conf
ip netns add clash
expect_T 'a foreign namespace is refused' 'a network namespace clash exists already.*rc=1' 'nslanes clash true'
T 'sudo -n /usr/local/libexec/nslanes-helper stop clash'
expect 'the foreign namespace stays' 'clash' -- ip netns list
ip netns delete clash
ip link add wg-clash type dummy
expect_T 'a foreign interface is refused' 'an interface wg-clash exists already.*rc=1' 'nslanes clash true'
expect 'the foreign interface stays' 'wg-clash.*rc=0' -- ip -br link show wg-clash
ip link delete wg-clash
rm /etc/nslanes/tunnels/clash.conf
echo '##### leftover of a killed run of nslanes is cleaned up'
systemctl stop nslanes@test; ip netns add test; touch /run/nslanes/owned/test
expect_T 'leftovers are cleaned up' '\[rc=0' 'nslanes test true'
r ls /run/nslanes/owned /run/nslanes/paused
echo '##### a configuration as providers and wg-quick write it: PresharedKey, MTU, Endpoint by name, PostUp & Co.'
# the name resolves in the main network (/etc/hosts); the hook lines must be left out, never run
(umask 077; wg genkey >c2.key; wg genpsk >psk.key)
wg set wgsrv peer "$(wg pubkey <c2.key)" preshared-key psk.key allowed-ips 10.99.0.3/32,fd99::3/128
echo '127.0.0.1 vpn.nslanes.test' >>/etc/hosts
cat >/etc/nslanes/tunnels/wgx.conf <<EOF
[Interface]
PrivateKey = $(cat c2.key)
Address = 10.99.0.3/32, fd99::3/128
DNS = 10.0.2.3
MTU = 1380
Table = off
SaveConfig = true
PreUp = touch /tmp/pwned-preup
PostUp = touch /tmp/pwned-postup
PreDown = touch /tmp/pwned-predown
PostDown = touch /tmp/pwned-postdown

[Peer]
PublicKey = $(wg pubkey <s.key)
PresharedKey = $(cat psk.key)
Endpoint = vpn.nslanes.test:51820
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF
chmod 600 /etc/nslanes/tunnels/wgx.conf
expect_T 'MTU, routes and endpoint by name' 'mtu 1380.*default dev wg-wgx.*200.*rc=0' 'nslanes wgx sh -c "ip -o link show wg-wgx | grep -o \"mtu [0-9]*\"; ip route; curl -s -m 5 -o /dev/null -w \"%{http_code}\n\" http://10.99.0.1:8000/"'
# a handshake with the second peer: the preshared key matched (with another one there is none)
expect 'PresharedKey' 'handshake with the second peer' -- sh -c "wg show wgsrv latest-handshakes | awk -v k=\$(wg pubkey <c2.key) '\$1 == k { print (\$2 > 0 ? \"handshake with the second peer\" : \"NO HANDSHAKE\") }'"
T 'sudo -n /usr/local/libexec/nslanes-helper stop wgx'
expect 'PostUp & Co. never run' '!(^|[[:space:]])/tmp/pwned' -- ls /tmp/pwned-preup /tmp/pwned-postup /tmp/pwned-predown /tmp/pwned-postdown
expect 'PostUp & Co. are reported' 'are ignored' -- journalctl -b --no-pager -o cat -u nslanes@wgx -g 'are ignored'

echo '##### nscd: its socket is not visible in a tunnel, lookups there do not go through it'
# a package of its own that not every distribution has; elsewhere a stand-in listens on its socket
nscd=
install_pkgs nscd && command -v nscd >/dev/null && nscd=1
systemctl stop nscd nscd.socket 2>/dev/null
start_nscd() {
    if [[ -n $nscd ]]; then systemctl start nscd
    else
        mkdir -p /run/nscd
        setsid python3 -c 'import socket,time; s=socket.socket(socket.AF_UNIX); s.bind("/run/nscd/socket"); s.listen(); time.sleep(900)' >/dev/null 2>&1 </dev/null &
    fi
    sleep 1
}
T 'nslanes test true'
T 'setsid nslanes test sh -c "sleep 8; ls -A /run/nscd; echo listed" >/tmp/nscd-later.log 2>&1 </dev/null & sleep 3'
start_nscd
echo "nscd: ${nscd:-a stand-in}"
expect 'the socket is there' 'rc=0' -- test -S /run/nscd/socket
# shellcheck disable=SC2016    # expanded in the tunnel
expect_T 'not in the tunnel' '^empty' 'nslanes test sh -c "test -z \"\$(ls -A /run/nscd)\" && echo empty"'
# shellcheck disable=SC2016
expect_family 'not with -4 either' '^empty.*nameserver' 'nslanes -4 test sh -c "test -z \"\$(ls -A /run/nscd)\" && echo empty; cat /etc/resolv.conf"'
if [[ -n $nscd ]]; then
    lookups() { nscd -g | awk '/^hosts cache:/ { h = 1 } /^[a-z]+ cache:/ && !/^hosts/ { h = 0 } h && /cache (hits|misses) on/ { n += $1 } END { print n + 0 }'; }
    # names nobody has asked for yet: glibc reads what nscd has in its cache without asking it
    n0=$(lookups)
    T 'nslanes test getent ahosts inside.nslanes.test; nslanes test getent ahosts deb.debian.org'
    n1=$(lookups); getent ahosts outside.nslanes.test >/dev/null; n2=$(lookups)
    check "nscd was not asked from the tunnel (lookups $n0 → $n1, then one outside → $n2)" test "$n0" = "$n1" -a "$n2" -gt "$n1"
fi
sleep 6
expect 'an nscd started later is not visible to a running program' '^listed' -- cat /tmp/nscd-later.log
T 'curl -s -m 10 -o /dev/null -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/'
# shellcheck disable=SC2016    # expanded by sh
expect 'not for the proxy' '^empty' -- sh -c 'p=$(pgrep -x microsocks | head -1); test -n "$p" && test -z "$(ls -A /proc/$p/root/run/nscd)" && echo empty'
systemctl stop nscd nscd.socket 2>/dev/null

echo '##### files in /etc replaced while programs run (NetworkManager, resolved, a package): the tunnel keeps its own'
# the kernel drops a mount when the file under it is replaced; the keeper of each program mounts it again
replaced() { local f; f=$(readlink -f "$1"); cp -a "$f" "$f.nslanes-new" && mv -f "$f.nslanes-new" "$f"; }
cat >/tmp/files.sh <<'EOF2'
look() { grep -q '^# nslanes' /etc/resolv.conf && r=own || r=MAIN; grep -qE '^hosts:.*(resolve|mdns)' /etc/nsswitch.conf && n=MAIN || n=own; echo "$1 resolv=$r nsswitch=$n"; }
look before; sleep 12; look after
EOF2
# openSUSE has only the one in /usr/etc; a tunnel gets its own version when it starts
[[ -e /etc/nsswitch.conf ]] || { cp /usr/etc/nsswitch.conf /etc/nsswitch.conf; systemctl stop nslanes@test; }
cp -a --remove-destination "$(readlink -f /etc/nsswitch.conf)" /root/nsswitch.ok
grep -q '^hosts:.*resolve' /etc/nsswitch.conf || sed -i 's/^hosts:.*/hosts: files resolve dns/' /etc/nsswitch.conf
T 'setsid nslanes test sh /tmp/files.sh >/tmp/files.log 2>&1 </dev/null & sleep 2'
T 'nslanes test sh -c "setsid sh /tmp/files.sh >/tmp/files6.log 2>&1 </dev/null &"; sleep 2'
# shellcheck disable=SC2154    # lib.sh: what the self-test says
[[ $families != *'-4: ok'* ]] || T 'setsid nslanes -4 test sh /tmp/files.sh >/tmp/files4.log 2>&1 </dev/null & sleep 2'
T 'curl -s -m 10 -o /dev/null -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/'
replaced /etc/resolv.conf; replaced /etc/nsswitch.conf
sleep 4
# shellcheck disable=SC2016    # expanded by sh
expect 'the proxy has its own files again' 'nslanes: DNS.*hosts: files myhostname dns' -- sh -c 'nsenter --mount -t "$(pgrep -x microsocks | head -1)" sh -c "cat /etc/resolv.conf; grep ^hosts /etc/nsswitch.conf"'
sleep 8
expect 'a running program has its own files again' 'before resolv=own nsswitch=own.after resolv=own nsswitch=own' -- cat /tmp/files.log
expect 'also one whose launcher has ended' 'before resolv=own nsswitch=own.after resolv=own nsswitch=own' -- cat /tmp/files6.log
[[ $families != *'-4: ok'* ]] || expect 'with -4 too' 'before resolv=own nsswitch=own.after resolv=own nsswitch=own' -- cat /tmp/files4.log
cat /root/nsswitch.ok >/etc/nsswitch.conf
expect_T 'the keeper is not a child of the program' 'no children' 'nslanes test python3 -c "
import os
try: os.wait(); print(\"A CHILD\")
except ChildProcessError: print(\"no children\")"'
sleep 3
# one, of the proxy
expect 'only the keeper of the proxy is left' '^1.\[rc' -- sh -c 'ps -eo args | grep -cE "^sh -c pid=.1 resolv="'

echo '##### an error in the settings: said as it is, and a tunnel still goes down'
T 'setsid nslanes wgx sleep 60 >/dev/null 2>&1 </dev/null & sleep 3'
cp -p /etc/nslanes/nslanes.conf /root/nslanes.conf.ok; echo 'EXCLUSIVE="Wrong"' >>/etc/nslanes/nslanes.conf
expect_T 'the error is named' 'invalid prefix in EXCLUSIVE.*rc=[1-9]' 'nslanes wgx true'
expect_T 'the overview works' 'wgx +wg +up.*rc=0' 'nslanes'
r systemctl stop nslanes@wgx
expect 'stopped, not failed' '^inactive' -- systemctl is-active nslanes@wgx
expect 'no namespace left' '!(^|[[:space:]])wgx' -- ip netns list
systemctl stop nslanes-proxy@test.service
expect_T 'the proxy closes connections' 'rc=[1-9]' 'curl -s -m 10 -o /dev/null -x socks5h://127.0.0.1:1081 http://10.99.0.1:8000/'
sleep 3
expect 'and does not start over and over' '^1.\[rc' -- sh -c 'journalctl -q -o cat --since -20s -u nslanes-proxy@test.service | grep -c "settings have an error"'
expect 'its port is kept' '^active' -- systemctl is-active nslanes-proxy@test.socket
systemctl stop nslanes-proxy@test.service
cp -p /root/nslanes.conf.ok /etc/nslanes/nslanes.conf
pkill -u tester -x sleep

echo '##### Address with its network, which AllowedIPs contains too; an administrator'"'"'s own file in /etc/netns; hosts: indented'
wg_tunnel net wgsrv 127.0.0.1:51820 10.99.0.5 '10.99.0.0/24, 0.0.0.0/0'
sed -i 's|^Address = .*|Address = 10.99.0.5/24|' /etc/nslanes/tunnels/net.conf
mkdir -p /etc/netns/net; echo '10.99.0.1 own.nslanes.test' >/etc/netns/net/hosts
cp -a --remove-destination "$(readlink -f /etc/nsswitch.conf)" /root/nsswitch.ok; sed -i 's/^hosts:.*/  hosts : resolve mdns4 dns/' /etc/nsswitch.conf
expect_T 'own network in AllowedIPs' 'default dev wg-net.*10\.99\.0\.0/24 dev wg-net.*own\.nslanes\.test.*200.*rc=0' 'nslanes net sh -c "ip route; cat /etc/hosts; curl -s -m 5 -o /dev/null -w \"%{http_code}\n\" http://10.99.0.1:8000/"'
expect_T 'an indented hosts: line' '^hosts: files myhostname dns.\[rc' 'nslanes net grep hosts: /etc/nsswitch.conf'
ln -s /nonexistent /etc/netns/net/adangling
T 'setsid nslanes net sh /tmp/files.sh >/tmp/files5.log 2>&1 </dev/null & sleep 2'
cat /root/nsswitch.ok >/etc/nsswitch.conf; replaced /etc/resolv.conf; replaced /etc/nsswitch.conf; sleep 12
expect 'its own files come back also beside a dangling link' 'before resolv=own nsswitch=own.after resolv=own nsswitch=own' -- cat /tmp/files5.log
r systemctl stop nslanes@net
expect 'the administrator'"'"'s file stays, ours are gone' '^adangling.hosts.\[rc=0' -- ls /etc/netns/net

echo '##### an exclusive group: a refused "permanent" changes nothing'
wg_tunnel grp-a wgsrv 127.0.0.1:51820 10.99.0.6; wg_tunnel grp-b wgsrv 127.0.0.1:51820 10.99.0.7
echo 'EXCLUSIVE="grp"' >>/etc/nslanes/nslanes.conf
T 'sudo -n /usr/local/libexec/nslanes-helper enable grp-a; setsid nslanes grp-a sleep 30 >/dev/null 2>&1 </dev/null & sleep 3'
expect_T 'refused: the other is in use' 'is in use.*rc=125' 'sudo -n /usr/local/libexec/nslanes-helper enable grp-b'
expect 'the other stays permanent' '^enabled' -- systemctl is-enabled nslanes@grp-a
pkill -u tester -x sleep; sleep 1
expect_T 'then it takes over' '\[rc=0' 'sudo -n /usr/local/libexec/nslanes-helper enable grp-b'
expect 'the other is not permanent any more' '^disabled' -- systemctl is-enabled nslanes@grp-a
expect 'nor up' '^inactive' -- systemctl is-active nslanes@grp-a
T 'sudo -n /usr/local/libexec/nslanes-helper disable grp-b'
expect 'permanent off leaves it up' '^active' -- systemctl is-active nslanes@grp-b
cp -p /root/nslanes.conf.ok /etc/nslanes/nslanes.conf

echo '##### a proxy switched on from a shell in a tunnel: the ports of the main network count'
(setsid python3 -m http.server --bind 127.0.0.1 1082 >/dev/null 2>&1 &); sleep 1
expect_T 'a port taken outside is skipped' '127\.0\.0\.1:1083.*rc=0' 'nslanes test nslanes --proxy wgx on'
T 'nslanes --proxy wgx off'
# bound without listening: ss does not show it
(setsid setpriv --reuid=65534 --regid=65534 --clear-groups python3 -c 'import socket,time; s=socket.socket(); s.bind(("127.0.0.1",1084)); time.sleep(60)' >/dev/null 2>&1 &); sleep 1
wg_tunnel bound wgsrv 127.0.0.1:51820 10.99.0.11
expect 'ss does not show the port' '^\[rc=0' -- ss -Hltn 'sport = :1084'
expect_T 'a port that cannot be had is skipped' '127\.0\.0\.1:1085.*rc=0' 'nslanes --proxy bound on'
expect_T 'the proxy works there' '200.*rc=0' 'curl -s -m 10 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1085 http://10.99.0.1:8000/'
T 'nslanes --proxy bound off; nslanes --stop -y bound'
sed -i '/^Address/a ListenPort = 51820' /etc/nslanes/tunnels/bound.conf
expect_T 'a ListenPort that is taken: the reason' 'has another program its ListenPort.*rc=1' 'nslanes bound true'
sed -i '/^ListenPort/d' /etc/nslanes/tunnels/bound.conf
expect_T 'without it' '\[rc=0' 'nslanes bound true'

echo '##### an exclusive group: a proxy connection takes no tunnel down that was started by hand, a program does'
echo 'EXCLUSIVE="grp"' >>/etc/nslanes/nslanes.conf
T 'nslanes --start grp-b'
T 'nslanes --proxy grp-a on'
grp_port=$(sed -n 's/^ListenStream=.*://p' /etc/systemd/system/nslanes-proxy@grp-a.socket.d/port.conf)
expect 'the proxy closes the connection' 'rc=[1-9]' -- curl -s -m 10 -o /dev/null -x "socks5h://127.0.0.1:$grp_port" http://10.99.0.1:8000/
expect 'the other tunnel stays up' '^active' -- systemctl is-active nslanes@grp-b
expect 'and the journal says why' 'grp-b is up' -- journalctl -b --no-pager -o cat -u nslanes-proxy@grp-a.service -g 'grp-b is up'
expect_T 'a program takes it down and says so' 'grp-b went down: only one grp-.*rc=0' 'nslanes grp-a true'
expect 'it is down' '^inactive' -- systemctl is-active nslanes@grp-b
T 'nslanes --proxy grp-a off'
cp -p /root/nslanes.conf.ok /etc/nslanes/nslanes.conf

echo '##### standard error without a terminal: as it comes, also when nslanes is killed'
# shellcheck disable=SC2016    # expanded by the tester's shell, up to the last of them
{
expect_T 'stderr comes at once' 'soon: .early.*end: .early.late. rc=3' 'nslanes test sh -c "echo early >&2; sleep 4; echo late >&2; exit 3" 2>/tmp/err.log & sleep 2; echo "soon: [$(cat /tmp/err.log)]"; wait $!; rc=$?; echo "end: [$(cat /tmp/err.log)] rc=$rc"'
expect_T 'a program may end with 125 itself' 'mine.*rc=125' 'nslanes test sh -c "echo mine >&2; exit 125" 2>&1 | cat; exit ${PIPESTATUS[0]}'
expect_T 'the helper says its error once' '^nslanes: unknown tunnel .nothere. [^:]*: [^:]*rc=1' 'nslanes nothere true'
expect_T 'a program left in the background does not hold nslanes up' 'took [0-3] s' 's=$SECONDS; nslanes test sh -c "sleep 20 &" 2>/tmp/err3.log; echo "took $((SECONDS - s)) s"'
pkill -u tester -x sleep
expect_T 'no files left' '^none' 'ls "${XDG_RUNTIME_DIR:-/tmp}" | grep "^nslanes-" || echo none'
}

echo '##### a new version installed while programs and the watcher run: they end as if nothing had happened'
# bash reads a script as it goes. The new version has a block where the old one ends: whoever read on there would
# run its lines; a new start skips them.
T 'setsid nslanes test sh -c "sleep 12; exit 7" >/dev/null 2>&1 </dev/null; echo "status $?" >/tmp/install-run.log' >/tmp/install-run.ssh 2>&1 &
run_pid=$!
sleep 2
T 'nslanes wgx sh -c "setsid sleep 14 >/dev/null 2>&1 </dev/null &"'
expect 'the watcher runs' '(^|[^n])active.*rc=0' -- systemctl is-active nslanes-reap-wgx.service
cp -a /root/src /root/src-new
for f in src/client/90-main.sh src/helper/90-main.sh; do
    awk '/^# --- main/ { print "if false; then"; for (i = 0; i < 700; i++) print "touch /tmp/read-on"; print "fi" } { print }' \
        /root/src/$f >/root/src-new/$f
done
expect 'install over running scripts' 'installed nslanes 0.0.1.*rc=0' -- make -s -C /root/src-new install VERSION=0.0.1-vmtest
wait "$run_pid"
expect 'the running nslanes ended with its program' 'status 7' -- cat /tmp/install-run.log
wait_for 40 sh -c '! systemctl -q is-active nslanes@wgx nslanes-reap-wgx.service'
expect 'the running watcher took its tunnel down' inactive -- systemctl is-active nslanes@wgx
expect 'nobody read on in the new version' 'rc=1' -- test -e /tmp/read-on
expect 'back to the version under test' 'rc=0' -- make -s install -C /root/src VERSION=0.0.0-vmtest
expect_T 'man page installed' 'run programs through VPN tunnels|No manual|not found|minimized' 'man nslanes | head -20'

echo '##### without systemd as the init system (MX Linux with sysvinit, Devuan …): a clear message, help still works'
# /run/systemd hidden in a mount namespace of its own: as on a system that booted another init
nosd() { unshare -m sh -c 'mount -t tmpfs nslanes-test /run/systemd && exec setpriv --reuid=tester --regid=tester --init-groups env HOME=/home/tester "$@"' sh "$@"; }
expect 'without systemd' 'does not run systemd as its init system.*rc=1' -- nosd nslanes test true
expect 'without systemd: menu' 'does not run systemd as its init system.*rc=1' -- nosd nslanes
expect 'without systemd: help' 'run programs through VPN tunnels' -- nosd sh -c 'nslanes --help | head -2'

echo '##### Makefile refuses a helper under a user-writable directory'
expect 'make refuses a writable directory' 'not owned by root or is writable.*rc=2' -- make -s -C /root/src install VERSION=0.0.0-vmtest LIBEXECDIR=/home/tester/libexec
expect 'nothing written there' 'rc=1' -- test -e /home/tester/libexec
expect_T 'proxy off' 'proxy for test is off.*rc=0' 'nslanes --proxy test off'
failed_units nslanes@clash.service nslanes@badkey.service
r pkgver microsocks
r journalctl -b --no-pager -o cat -p warning -u 'nslanes*'
denials
end_test
