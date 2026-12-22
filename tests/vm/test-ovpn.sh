#!/bin/bash
# nslanes VM test of OpenVPN tunnels: a local OpenVPN server (user name + password) in the VM's main network,
# tunnels "ov" (right password) and "ovbad" (wrong one) through it. The client configuration carries lines that
# must be left out (up, setenv, management); the server pushes routes and DNS in both forms.
# shellcheck disable=SC1091    # /etc/os-release of the VM
exec > /dev/ttyS1 2>&1
echo "=== NSLANES-TEST START $(. /etc/os-release; echo "$PRETTY_NAME") $(uname -r)"
export SYSTEMD_PAGER="" PAGER=cat
r() { echo "--- $*"; "$@"; echo "[rc=$?]"; }
T() { echo "--- tester: $1"; su - tester -c "$1"; echo "[rc=$?]"; }
export DEBIAN_FRONTEND=noninteractive
apt-get -qq update >/dev/null && apt-get -qq install -y openvpn openssl microsocks nftables make curl python3 sudo >/dev/null 2>&1; echo "apt rc=$?"
echo "openvpn: $(openvpn --version | head -1)"
PS4='+ '; set -x
useradd -m -s /bin/bash tester
mkdir -p /root/src && tar xf /root/nslanes.tar -C /root/src && cd /root/src || exit 1
r make -s install VERSION=0.0.0-vmtest
usermod -aG nslanes tester

# --- PKI and server ---
mkdir -p /root/pki && cd /root/pki || exit 1
ec() { openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$1.key" -subj "/CN=$1" "${@:2}" 2>/dev/null; }
ec ca -x509 -days 2 -out ca.crt
ec server -out server.csr
openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 2 -out server.crt \
    -extfile <(printf 'extendedKeyUsage=serverAuth\nkeyUsage=digitalSignature,keyAgreement\n') 2>/dev/null
timeout 20 openvpn --genkey secret tc.key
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
keepalive 10 60
script-security 2
auth-user-pass-verify /root/ovauth.sh via-file
verify-client-cert none
username-as-common-name
verb 3
EOF
# cloud-init (Debian 13) runs this under a Type=notify unit: with NOTIFY_SOCKET set, OpenVPN built with
# systemd does not fork for --daemon and the script would hang here
env -u NOTIFY_SOCKET timeout 30 openvpn --config server.conf --daemon --log /root/server.log </dev/null; echo "server rc=$?"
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
T 'nslanes'
T 'nslanes ov sh -c "ip -br addr; ip route; ip -6 route; cat /etc/resolv.conf"'
T 'nslanes ov curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://10.98.0.1:8000/'
T 'nslanes ov curl -s -m 10 -o /dev/null -w "%{http_code}\n" https://deb.debian.org/'
T 'nslanes -6 ov curl -s -m 5 -o /dev/null -w "%{http_code}\n" "http://[fd98::1]:8000/"'
T 'nslanes -4 ov curl -s -m 5 -o /dev/null -w "%{http_code}\n" "http://[fd98::1]:8000/"'
r journalctl -b --no-pager -o cat -u nslanes@ov -g 'left out|nslanes:'

echo '##### the main network is untouched, the dropped lines did nothing'
r ls /tmp/pwned-up /tmp/pwned-long
r ss -Hltn 'sport = :7505'
[[ $(md5sum /etc/resolv.conf) == "$md5_before" ]] && echo "main resolv.conf unchanged" || echo "MAIN RESOLV.CONF CHANGED"
[[ $(routes) == "$route_before" ]] && echo "main routes unchanged" || { echo "MAIN ROUTES CHANGED"; diff <(echo "$route_before") <(routes); }
r ip -br link

echo '##### proxy'
T 'nslanes --proxy ov on'
r curl -s -m 10 -o /dev/null -w "%{http_code}\n" -x socks5h://127.0.0.1:1081 http://10.98.0.1:8000/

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
for i in $(seq 30); do (( $(init) > n0 )) && break; sleep 1; done; echo "connected again after ${i}s"
r journalctl -b --no-pager -o cat -u nslanes@ov -g 'SIGUSR1|ovpn-up|Initialization Sequence'
T 'nslanes ov curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://10.98.0.1:8000/'
r systemctl is-active nslanes@ov
sleep 14; r cat /tmp/gap.log

echo '##### openvpn killed alone (SIGTERM): unit fails, everything cleaned up'
r kill -TERM "$ovpid"
sleep 4
r systemctl is-active nslanes@ov
r journalctl -b --no-pager -o cat -u nslanes@ov -n 4
r ip netns list
r ip -br link
T 'nslanes'
pkill -x sleep || true

echo '##### stop while a program runs: inactive, not failed'
T 'setsid nslanes ov sleep 60 >/dev/null 2>&1 < /dev/null & sleep 3'
T 'sudo -n /usr/local/libexec/nslanes-helper stop ov'
r systemctl is-active nslanes@ov
pkill -x sleep || true

echo '##### wrong password, both files, unit-only subcommands'
T 'nslanes ovbad true'
T 'nslanes both true'
T 'sudo -n /usr/local/libexec/nslanes-helper ovpn-up ov'
T 'script_type=up dev=ov-ov /usr/local/libexec/nslanes-helper ovpn-up ov'
r /usr/local/libexec/nslanes-helper ovpn-up ov

T 'nslanes --proxy ov off'
r systemctl --failed --no-legend
r journalctl -b --no-pager -o cat -p warning -u 'nslanes*'
echo "=== NSLANES-TEST END"
