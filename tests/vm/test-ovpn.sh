#!/bin/bash
# nslanes VM test of OpenVPN tunnels: a local OpenVPN server (user name + password) in the
# VM's main network, tunnels "ov" (right password) and "ovbad" (wrong one) through it. The client configuration
# carries lines that must be left out (up, setenv, management); the server pushes routes, DNS in both forms and a log
# level that would log keys.
# A second server (TCP, client certificate only, tls-auth) for tunnel "ovcert" with two remotes, the second one
# by name.
# shellcheck disable=SC1091    # /etc/os-release of the VM
# output through a pipe to the second serial port: programs SELinux confines may write into a pipe,
# not onto the port itself (the denial is not even logged)
exec > >(exec cat >/dev/ttyS1) 2>&1
echo "=== NSLANES-TEST START $(. /etc/os-release; echo "$PRETTY_NAME") $(uname -r)"
mkdir -p /root/src && tar xf /root/nslanes.tar -C /root/src || exit 1
. /root/src/tests/vm/lib.sh || exit 1
selinux_info
pkgs openvpn openssl microsocks nftables make curl python3 sudo openssh-server
echo "openvpn: $(openvpn --version | head -1)"
PS4='+ '; set -x
add_tester
cd /root/src || exit 1
expect 'make install' 'installed nslanes 0.0.0-vmtest.*rc=0' -- make -s install VERSION=0.0.0-vmtest
usermod -aG nslanes tester

# --- PKI and server ---
ovpn_pki
cd /root/pki || exit 1
cat >/root/ovauth.sh <<'EOF'
#!/bin/sh
[ "$(sed -n 1p "$1")" = user ] && [ "$(sed -n 2p "$1")" = secret ]
EOF
chmod 755 /root/ovauth.sh
cat >server.conf <<'EOF'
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
server-ipv6 fd98::/64
push "redirect-gateway def1"
push "route 10.200.0.0 255.255.0.0"
push "dhcp-option DNS 10.0.2.3"
push "dhcp-option DOMAIN bad;name"
push "dns server 1 address 10.0.2.3"
push "dns server 1 address fd98::53"
push "dns search-domains example.test"
push "verb 9"
push "\"verb\" 9"
push "'verb' 9"
push "\\ verb 9"
push " verb 9"
push "bind-dev lo"
keepalive 10 60
script-security 2
auth-user-pass-verify /root/ovauth.sh via-file
verify-client-cert none
username-as-common-name
verb 3
EOF
ovpn_daemon server.conf /root/server.log; echo "server rc=$?"
sysctl -qw net.ipv4.ip_forward=1
nft add table ip nat; nft 'add chain ip nat post { type nat hook postrouting priority 100; }'; nft add rule ip nat post ip saddr 10.98.0.0/24 masquerade
(cd /tmp && setsid python3 -m http.server --bind :: 8000 >/dev/null 2>&1 &)
sleep 3
ss -Hlun sport = :1194 | grep -q . || { echo "SERVER NOT LISTENING"; tail -n 30 /root/server.log; }

# --- client configurations ---
{
    printf 'client\ndev tun\nproto udp\nremote 127.0.0.1 1194\nnobind\nremote-cert-tls server\nauth-user-pass\n'
    printf 'script-security 2\nup "/bin/touch /tmp/pwned-up"\nroute-up /bin/false\nsetenv FOO bar\nmanagement 127.0.0.1 7505\nverb 3\n'
    # the attack from the security review: OpenVPN reads a block in pieces of 255 bytes, so the end of a long
    # comment line would count as a directive of its own
    printf '<ca>\n'; head -n 1 ca.crt
    printf '#%s</ca>%swritepid /tmp/pwned-long\n' "$(printf 'A%.0s' {1..254})" "$(printf 'B%.0s' {1..250})"
    tail -n +2 ca.crt; printf '</ca>\n<tls-crypt>\n'; cat tc.key; printf '</tls-crypt>\n'
} >/etc/nslanes/tunnels/ov.ovpn
cp /etc/nslanes/tunnels/ov.ovpn /etc/nslanes/tunnels/ovbad.ovpn
printf 'user\nsecret\n' >/etc/nslanes/tunnels/ov.auth
printf 'user\nwrong\n' >/etc/nslanes/tunnels/ovbad.auth
: >/etc/nslanes/tunnels/both.conf; : >/etc/nslanes/tunnels/both.ovpn
chmod 600 /etc/nslanes/tunnels/*
cd /root || exit 1
routes() { { ip route; ip -6 route; } | sed 's/ expires [0-9]*sec//'; }
md5_before=$(md5sum /etc/resolv.conf); route_before=$(routes)
set +x

echo '##### connect, addresses, routes, DNS'
T 'nslanes --version'
expect_T 'overview' 'both +[?] +2 files.*ov +ovpn +down' 'nslanes'
expect_T 'pushed addresses, routes and DNS' 'ov-ov .*10\.98\.0\.[0-9]+/24 fd98::[0-9a-f]+/64.*default dev ov-ov.*default dev ov-ov.*nameserver 10\.0\.2\.3.*rc=0' 'nslanes ov sh -c "ip -br addr; ip route; ip -6 route; cat /etc/resolv.conf"'
expect_T 'through the tunnel' '200.*rc=0' 'nslanes ov curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://10.98.0.1:8000/'
soft_expect_T 'internet through the tunnel' '200.*rc=0' 'nslanes ov curl -s -m 10 -o /dev/null -w "%{http_code}\n" https://deb.debian.org/'
expect_family '-6 allows IPv6' '200.*rc=0' 'nslanes -6 ov curl -s -m 5 -o /dev/null -w "%{http_code}\n" "http://[fd98::1]:8000/"'
expect_family '-4 blocks IPv6' '000.*rc=[1-9]' 'nslanes -4 ov curl -s -m 5 -o /dev/null -w "%{http_code}\n" "http://[fd98::1]:8000/"'
expect 'what is left out is reported' 'left out .*: dev script-security up route-up setenv management' -- journalctl -b --no-pager -o cat -u nslanes@ov -g 'left out|nslanes:'
expect 'the pushed verb is ignored' 'removed by filter: .verb 9' -- journalctl -b --no-pager -o cat -u nslanes@ov -g 'removed by filter: .verb'

expect 'no level changed' 'rc=1' -- journalctl -b --no-pager -o cat -u nslanes@ov -g 'level changed'
echo '##### the main network is untouched, the dropped lines did nothing'
expect 'the lines left out did nothing' '!(^|[[:space:]])/tmp/pwned' -- ls /tmp/pwned-up /tmp/pwned-long
expect 'no management port' '!LISTEN' -- ss -Hltn 'sport = :7505'
untouched() {
    check 'main resolv.conf unchanged' test "$(md5sum /etc/resolv.conf)" = "$md5_before"
    check 'main routes unchanged' test "$(routes)" = "$route_before" || diff <(echo "$route_before") <(routes)
}
untouched
r ip -br link

echo '##### proxy'
expect_T 'proxy on' 'socks5h://127\.0\.0\.1:1081.*rc=0' 'nslanes --proxy ov on'
expect 'through the proxy' '200.*rc=0' -- curl -s -m 10 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://10.98.0.1:8000/

echo '##### reconnect (SIGUSR1) while a program runs'
T 'setsid nslanes ov sleep 90 >/dev/null 2>&1 < /dev/null & sleep 3'
main=$(systemctl show -P MainPID nslanes@ov); ovpid=$(pgrep -P "$main" -x openvpn); echo "main=$main openvpn=$ovpid"
# a program in the tunnel watches the reconnect: the server gives the same address again (no duplicate-cn),
# so OpenVPN keeps the device and the default route must never be missing; no other device may appear
cat >/tmp/gapwatch.sh <<'EOF2'
end=$(( $(date +%s) + 15 )) n=0 miss=0 other=0 first= last=
while [ "$(date +%s)" -lt "$end" ]; do
    ip -4 route show default | grep -q . || { miss=$((miss + 1)); last=$(date +%T.%N); first=${first:-$last}; }
    ip -o link | grep -vqE '^[0-9]+: (lo|ov-ov): ' && other=$((other + 1))
    n=$((n + 1))
done
echo "checks: $n, without a default route: $miss (${first:--} … ${last:--}), another device seen: $other"
EOF2
T 'setsid nslanes ov sh /tmp/gapwatch.sh >/tmp/gap.log 2>&1 </dev/null & sleep 2'
init() { journalctl -b -q --no-pager -o cat -u nslanes@ov -g 'Initialization Sequence Completed' | wc -l; }
n0=$(init)
r kill -USR1 "$ovpid"
for i in $(seq 30); do (( $(init) > n0 )) && break; sleep 1; done
if (( i < 30 )); then verdict PASS 'reconnect' "after ${i}s"; else verdict FAIL 'reconnect'; fi
r journalctl -b --no-pager -o cat -u nslanes@ov -g 'SIGUSR1|ovpn-up|Initialization Sequence'
expect 'the pushed bind-dev is ignored' 'removed by filter: .bind-dev' -- journalctl -b --no-pager -o cat -u nslanes@ov -g 'removed by filter: .bind'
expect 'also at the reconnect' 'rc=1' -- journalctl -b --no-pager -o cat -u nslanes@ov -g 'Using bind-dev'
expect_T 'through the tunnel after the reconnect' '200.*rc=0' 'nslanes ov curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://10.98.0.1:8000/'
expect 'the unit stays active' '(^|[^n])active.*rc=0' -- systemctl is-active nslanes@ov
sleep 14; expect 'no gap during the reconnect' 'without a default route: 0 .*another device seen: 0' -- cat /tmp/gap.log

echo '##### packets of another local user to the port of OpenVPN: neither the journal nor the tunnel suffers'
# nobody has not even a login; the port is on all addresses
cat >/tmp/flood.py <<'EOF2'
import socket, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
n, end = 0, time.time() + 6
while time.time() < end:
    s.sendto(b"x" * 40, ("127.0.0.1", int(sys.argv[1])))
    n += 1
print("sent", n)
EOF2
port=$(ss -Huanp | sed -n 's/.* [^ ]*:\([0-9]*\) .*"openvpn",pid='"$ovpid"',.*/\1/p' | head -n 1); echo "port ${port:-NONE}"
head -c 30000000 /dev/zero >/tmp/30M; rejected() { journalctl -b -q --no-pager -o cat -u nslanes@ov -g 'packet rejected' | wc -l; }
n0=$(rejected)
setpriv --reuid=65534 --regid=65534 --clear-groups python3 /tmp/flood.py "$port" & flood=$!
sleep 1
expect_T '30 MB through the tunnel meanwhile' '200 [0-4]\..*rc=0' 'nslanes ov curl -s -m 20 -o /dev/null -w "%{http_code} %{time_total}\n" http://10.98.0.1:8000/30M'
wait "$flood"; sleep 1; n1=$(rejected)
check "a few lines in the journal ($n0 → $n1)" test "$n1" -gt "$n0" -a "$n1" -lt $(( n0 + 2000 ))
rm /tmp/30M

echo '##### openvpn killed alone (SIGTERM): unit fails, everything cleaned up'
T 'curl -s -m 10 -o /dev/null -x socks5h://127.0.0.1:1081 http://10.98.0.1:8000/'
expect 'the proxy runs' '^active' -- systemctl is-active nslanes-proxy@ov.service
r kill -TERM "$ovpid"
sleep 4
expect 'openvpn killed: the unit fails' 'failed' -- systemctl is-active nslanes@ov
expect 'openvpn killed: the reason' 'openvpn ended' -- journalctl -b --no-pager -o cat -u nslanes@ov -n 4
expect 'openvpn killed: the reason is kept' 'openvpn ended' -- cat /run/nslanes/health/ov.failed
expect 'openvpn killed: no namespace left' '!ov' -- ip netns list
expect 'openvpn killed: the proxy in it has ended too' '^inactive' -- systemctl is-active nslanes-proxy@ov.service
expect 'through the proxy, which starts the tunnel again' '200.*rc=0' -- curl -s -m 20 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://10.98.0.1:8000/
r ip -br link
T 'nslanes'
pkill -x sleep || true

echo '##### stop while a program runs: inactive, not failed'
T 'setsid nslanes ov sleep 60 >/dev/null 2>&1 < /dev/null & sleep 3'
T 'sudo -n /usr/local/libexec/nslanes-helper stop ov'
expect 'stop: inactive, not failed' 'inactive' -- systemctl is-active nslanes@ov
pkill -x sleep || true

echo '##### wrong password, both files, unit-only subcommands'
expect_T 'a wrong password' 'refused the user name or password.*rc=1' 'nslanes ovbad true'
expect_T 'failed in the overview' 'ovbad +ovpn +failed' 'nslanes --status'
expect_T 'the reason is kept for the group' 'refused the user name or password.*rc=0' 'cat /run/nslanes/health/ovbad.failed'
expect_T 'two configurations' 'has several configurations.*rc=1' 'nslanes both true'
expect_T 'ovpn-up is not for the group' 'password is required.*rc=1' 'sudo -n /usr/local/libexec/nslanes-helper ovpn-up ov'
T 'script_type=up dev=ov-ov /usr/local/libexec/nslanes-helper ovpn-up ov'
expect 'ovpn-up only from its unit' 'runs only as OpenVPN.*rc=125' -- /usr/local/libexec/nslanes-helper ovpn-up ov

echo '##### a server that asks: a token, a restart and then a refusal with a question – nobody is asked, the tunnel ends'
sed -e 's/^port .*/port 1197/; s/^dev .*/dev tunsrv4/; s/^server .*/server 10.95.0.0 255.255.255.0/; /^server-ipv6/d; /^push/d; /^auth-user-pass-verify/d' /root/pki/server.conf >/root/pki/server4.conf
printf 'management 127.0.0.1 7600\nmanagement-client-auth\npush "auth-token testtoken"\n' >>/root/pki/server4.conf
cat >/root/asks.py <<'EOF2'
import socket, threading
s = socket.create_connection(("127.0.0.1", 7600))
n = 0
def send(line):
    print(">>", line, flush=True)
    s.sendall((line + "\n").encode())
for line in s.makefile():
    if line.startswith((">CLIENT:CONNECT", ">CLIENT:REAUTH")):
        _, cid, kid = line.strip().split(",")
        n += 1
        if n == 1:
            send(f"client-auth-nt {cid} {kid}")
            threading.Timer(3, send, [f"client-kill {cid}"]).start()
        else:
            send(f'client-deny {cid} {kid} "test" "CRV1:R:c3RhdGU:dXNlcg==:text of the server"')
EOF2
ovpn_daemon /root/pki/server4.conf /root/server4.log; sleep 1
python3 /root/asks.py >/root/asks.log 2>&1 </dev/null & asks=$!
sed 's/^remote .*/remote 127.0.0.1 1197/' /etc/nslanes/tunnels/ov.ovpn >/etc/nslanes/tunnels/ovasks.ovpn
cp -p /etc/nslanes/tunnels/ov.auth /etc/nslanes/tunnels/ovasks.auth; chmod 600 /etc/nslanes/tunnels/ovasks.*
expect_T 'it connects' '\[rc=0' 'sudo -n /usr/local/libexec/nslanes-helper start ovasks'
wait_for 30 is_down ovasks
expect 'the server has asked' 'client-deny' -- cat /root/asks.log
expect 'the tunnel has ended' '^failed' -- systemctl is-active nslanes@ovasks
expect 'nobody is asked' '^none' -- sh -c 'ls -A /run/systemd/ask-password | grep . || echo none'
expect 'the reason' 'refused the user name or password' -- cat /run/nslanes/health/ovasks.failed
kill "$asks"
echo '##### a key with a passphrase: said, not asked for'
openssl pkey -in /root/pki/client.key -aes256 -passout pass:test -out /root/pki/client-enc.key
{ printf 'client\nproto udp\nremote 127.0.0.1 1194\n'
  for b in ca:ca.crt cert:client.crt key:client-enc.key; do printf '<%s>\n' "${b%%:*}"; cat "/root/pki/${b#*:}"; printf '</%s>\n' "${b%%:*}"; done; } >/etc/nslanes/tunnels/ovenc.ovpn
chmod 600 /etc/nslanes/tunnels/ovenc.ovpn
expect_T 'a key with a passphrase' 'wants to ask for a password.*rc=1' 'timeout 30 nslanes ovenc true'

echo '##### certificate only (no user name), TCP, two remotes: the first refuses, the second by name; tls-auth'
# a second server as many own and company servers are set up; the name resolves in the main network (/etc/hosts)
cat >/root/pki/server2.conf <<'EOF'
port 1195
proto tcp
dev tunsrv2
dev-type tun
ca /root/pki/ca.crt
cert /root/pki/server.crt
key /root/pki/server.key
dh none
tls-auth /root/pki/tc.key 0
remote-cert-tls client
topology subnet
server 10.97.0.0 255.255.255.0
push "redirect-gateway def1"
push "dhcp-option DNS 10.0.2.3"
keepalive 10 60
verb 3
EOF
ovpn_daemon /root/pki/server2.conf /root/server2.log
echo "server2 rc=$?"
echo '127.0.0.1 vpn.nslanes.test' >>/etc/hosts
sleep 3
ss -Hltn sport = :1195 | grep -q . || { echo "SERVER2 NOT LISTENING"; tail -n 30 /root/server2.log; }
{
    printf 'client\ndev tun\nproto tcp-client\nremote 127.0.0.1 1999   # nobody there\nremote vpn.nslanes.test 1195 tcp-client\n'
    printf 'connect-retry 1\nnobind\nremote-cert-tls server\nkey-direction 1\nverb 3\n'
    # the certificate with its readable copy before it, as easy-rsa writes it
    openssl x509 -in /root/pki/client.crt -text >/root/pki/client-text.crt
    for b in ca:ca.crt cert:client-text.crt key:client.key tls-auth:tc.key; do
        printf '<%s>\n' "${b%%:*}"; cat "/root/pki/${b#*:}"; printf '</%s>\n' "${b%%:*}"
    done
} >/etc/nslanes/tunnels/ovcert.ovpn
chmod 600 /etc/nslanes/tunnels/ovcert.ovpn
expect_T 'certificate, TCP, second remote, tls-auth' 'ov-ovcert .*10\.97\.0\.[0-9]+/24.*200.*rc=0' 'nslanes ovcert sh -c "ip -br addr; ip route; curl -s -m 5 -o /dev/null -w \"%{http_code}\n\" http://10.97.0.1:8000/"'
r journalctl -b --no-pager -o cat -u nslanes@ovcert -g 'TCP|refused|Peer Connection Initiated|Initialization Sequence|nslanes:'
T 'sudo -n /usr/local/libexec/nslanes-helper stop ovcert'
expect 'stop ovcert' 'inactive' -- systemctl is-active nslanes@ovcert

echo '##### tls-crypt-v2: a key of its own for every client'
env -u NOTIFY_SOCKET timeout 20 openvpn-testserver --genkey tls-crypt-v2-server /root/pki/tc2s.key
env -u NOTIFY_SOCKET timeout 20 openvpn-testserver --tls-crypt-v2 /root/pki/tc2s.key --genkey tls-crypt-v2-client /root/pki/tc2c.key
sed -e 's/^port .*/port 1196/; s/^proto .*/proto udp/; s/^dev .*/dev tunsrv3/; s/^server .*/server 10.96.0.0 255.255.255.0/' \
    -e 's|^tls-auth .*|tls-crypt-v2 /root/pki/tc2s.key|' /root/pki/server2.conf >/root/pki/server3.conf
ovpn_daemon /root/pki/server3.conf /root/server3.log
sleep 2
{
    printf 'client\ndev tun\nproto udp\nremote 127.0.0.1 1196\nremote-cert-tls server\nverb 3\n'
    for b in ca:ca.crt cert:client.crt key:client.key tls-crypt-v2:tc2c.key; do
        printf '<%s>\n' "${b%%:*}"; cat "/root/pki/${b#*:}"; printf '</%s>\n' "${b%%:*}"
    done
} >/etc/nslanes/tunnels/ovtc2.ovpn
chmod 600 /etc/nslanes/tunnels/ovtc2.ovpn
expect_T 'tls-crypt-v2' 'ov-ovtc2 .*10\.96\.0\.[0-9]+/24.*200.*rc=0' 'nslanes ovtc2 sh -c "ip -br addr; curl -s -m 5 -o /dev/null -w \"%{http_code}\n\" http://10.96.0.1:8000/"'
T 'sudo -n /usr/local/libexec/nslanes-helper stop ovtc2'

echo '##### a tunnel whose server does not answer does not hold up the others'
{ printf 'client\nproto udp\nremote 203.0.113.1 1194\n'
  for b in ca:ca.crt cert:client.crt key:client.key; do
      printf '<%s>\n' "${b%%:*}"; cat "/root/pki/${b#*:}"; printf '</%s>\n' "${b%%:*}"
  done; } >/etc/nslanes/tunnels/ovdead.ovpn
chmod 600 /etc/nslanes/tunnels/ovdead.ovpn
T 'setsid nslanes ovdead true >/dev/null 2>&1 </dev/null & sleep 2'
expect 'it is still starting' '^activating' -- systemctl is-active nslanes@ovdead
expect_T 'another tunnel starts meanwhile' 'in time' 'timeout 20 nslanes ovcert true && echo in time'
r systemctl stop nslanes@ovdead

echo '##### a permanent tunnel comes up without its server, as at boot'
r systemctl enable -q nslanes@ovdead
expect 'it is up at once' 'rc=0' -- timeout 15 systemctl start nslanes@ovdead
expect_T 'and says that it is connecting' 'ovdead +ovpn +connecting +permanent' 'nslanes --status'
T 'nslanes --permanent ovdead off'
expect_T '--stop' 'ovdead is down.*rc=0' 'nslanes --stop ovdead'
expect 'it is down' '^inactive' -- systemctl is-active nslanes@ovdead

echo '##### a start interrupted with Ctrl+C: it is taken back, and another tunnel of the exclusive group is alone'
for n in dead cert; do cp -p /etc/nslanes/tunnels/ov$n.ovpn /etc/nslanes/tunnels/ovx-$n.ovpn; done
echo 'EXCLUSIVE="ovx"' >>/etc/nslanes/nslanes.conf
T 'timeout -s INT 4 nslanes ovx-dead true'
sleep 2
expect 'the interrupted start is taken back' '^(inactive|failed)' -- systemctl is-active nslanes@ovx-dead
r systemctl start --no-block nslanes@ovx-dead; sleep 2
expect 'one that is starting' '^activating' -- systemctl is-active nslanes@ovx-dead
expect_T 'the other one of the group' 'alone.*rc=0' 'timeout 30 nslanes ovx-cert sh -c "systemctl is-active nslanes@ovx-dead | grep -xE \"inactive|failed\" && echo alone"'
sed -i '$d' /etc/nslanes/nslanes.conf
expect_T 'an option after the tunnel' 'goes before the tunnel: nslanes -6 ovcert curl.*rc=1' 'nslanes ovcert -6 curl'

expect_T 'proxy off' 'is off.*rc=0' 'nslanes --proxy ov off'
failed_units nslanes@ovasks.service nslanes@ovenc.service nslanes@ovbad.service nslanes@ovdead.service nslanes@ovx-dead.service
r journalctl -b --no-pager -o cat -p warning -u 'nslanes*'
denials
end_test
