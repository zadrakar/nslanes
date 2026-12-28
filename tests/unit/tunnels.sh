#!/bin/bash
# SPDX-License-Identifier: MIT
# tunnels.sh – the root part of nslanes-helper without root: how a tunnel is put together and taken down (WireGuard,
# OpenVPN's up script, network ports), and the whole helper with its subcommands. ip, wg, nft, systemctl … are stand-ins
# that write down what they are asked for and remember which device is in which namespace; every path of the system is in
# a directory of the test. The real thing is in tests/vm.
# shellcheck disable=SC1091,SC2010,SC2016,SC2028,SC2143,SC2030,SC2031,SC2034,SC2154,SC2317,SC2329    # variables and functions of the helper, read below
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
t=$(mktemp -d) && trap 'rm -rf "${t:?}"' EXIT
umask 022
bad=0 nl=$'\n'
complain() { echo "tunnels.sh: $*" >&2; bad=1; }
is() { [[ $3 == "$2" ]] || complain "$1: expected '$2', got '$3'"; }                # is NAME WANTED GOT
has() { [[ $3 == *"$2"* ]] || complain "$1: expected something with '$2', got '$3'"; }
hasnt() { [[ $3 != *"$2"* ]] || complain "$1: '$2' must not be there: '$3'"; }

# --- a system of our own -------------------------------------------------------------------------------------
mkdir -p "$t/bin"
sed -e "s|/etc/netns|$t/etc/netns|g; s|/etc/nslanes|$t/etc/nslanes|g; s|/etc/systemd|$t/etc/systemd|g" \
    -e "s|/etc/NetworkManager|$t/etc/NetworkManager|g; s|/run/systemd/netif|$t/run/netif|g" \
    -e "s|\(/usr\)\?/etc/nsswitch.conf|$t\1/etc/nsswitch.conf|g; s|/sys/class/net|$t/net|g; s|/run/netns|$t/run/netns|g" \
    -e "s|/run/nslanes|$t/run/nslanes|g; s|/run/nscd|$t/run/nscd|g; s|/proc/self/cgroup|$t/cgroup|g" \
    -e "s|^PATH=.*|PATH=$t/bin:/usr/bin:/bin|; s|@VERSION@|0.0.0-test|; s|@LIBEXECDIR@|$t/bin|" src/helper/*.sh >"$t/bin/nslanes-helper"
chmod +x "$t/bin/nslanes-helper"
# nothing of the system may be left in it but what is only read (a line of the messages, comments)
if left=$(grep -nE '(>|rm |mkdir |install |mv |mount ).*[ "](/etc|/run|/sys)/' "$t/bin/nslanes-helper" | grep -vE '^[0-9]+: *#|/etc/resolv.conf|\$to'); then
    complain "paths of the system in the test's helper:$nl$left"; exit 1
fi

stand_in() { { printf '#!/bin/bash\nt=%q\n' "$t"; cat; } >"$t/bin/$1"; chmod +x "$t/bin/$1"; }
log='echo "${0##*/} $*" >>"$t/calls"; '
# ip: a device is a file "MAC" in dev/NAMESPACE/, the main network is dev/main. $t/refuse: a pattern of calls that fail
stand_in ip <<'S'
args="$*"
ns=main
[[ $1 != -n ]] || { ns=$2; shift 2; }
opts=
while [[ ${1:-} == -* ]]; do opts+=" $1"; shift; done
# questions are not written down
case "$1 $2" in
    'link show'|'address show'|'route show'|'route get'|'netns list'|'netns pids'|'netns exec') ;;
    *) echo "ip $args" >>"$t/calls" ;;
esac
[[ "$1 $2 $3" != 'link set lo' ]] || exit 0
[[ ! -s $t/refuse || $args != *$(<"$t/refuse")* ]] || { echo "RTNETLINK answers: refused" >&2; exit 2; }
last=${*: -1}
case "$1 $2" in
    'link show')
        d=$last; [[ -e $t/dev/$ns/$d ]] || { echo "Device \"$d\" does not exist." >&2; exit 1; }
        echo "2: $d: <BROADCAST> mtu 1500 link/ether $(<"$t/dev/$ns/$d") brd ff:ff:ff:ff:ff:ff" ;;
    'link add') : >"$t/dev/$ns/$3" ;;
    'link delete') [[ -e $t/dev/$ns/$3 ]] && rm "$t/dev/$ns/$3" ;;
    'link set')
        d=$3; [[ $d != dev ]] || d=$4
        [[ -e $t/dev/$ns/$d ]] || { echo "Cannot find device \"$d\"" >&2; exit 1; }
        if [[ $* == *' netns '* ]]; then
            to=${last##*/}; [[ $last != /proc/1/ns/net ]] || to=main
            [[ $last == /* && -d $t/dev/$to ]] || { echo "ip: a namespace without a path, or none: $last" >&2; exit 1; }
            mv "$t/dev/$ns/$d" "$t/dev/$to/$d"
        fi ;;
    'address show') cat "$t/addresses" "$t/addresses-$ns" 2>/dev/null ;;
    'route show')   cat "$t/routes" 2>/dev/null ;;
    'netns add')    mkdir "$t/dev/$3"; mkdir -p "$t/run/netns"; : >"$t/run/netns/$3" ;;
    'netns delete') [[ -d $t/dev/$3 ]] || exit 1; rm -r "$t/dev/$3"; rm -f "$t/run/netns/$3" ;;
    'netns list')   ls "$t/run/netns" 2>/dev/null ;;
    'netns pids')   cat "$t/pids" 2>/dev/null ;;
    'netns exec')   ns=$3; shift 3; [[ -d $t/dev/$ns ]] || { echo "Cannot open network namespace \"$ns\"" >&2; exit 1; }
                    # it mounts the tunnel's files over those in /etc
                    [[ ! -e $t/etc/netns/$ns/nsswitch.conf ]] || ln -f "$t/etc/netns/$ns/nsswitch.conf" "$t/etc/nsswitch.conf"
                    NETNS=$ns exec "$@" ;;
esac
exit 0
S
stand_in nft <<'S'
case $1 in
    list) cat "$t/nft" 2>/dev/null ;;
    -f)   echo "nft in $NETNS" >>"$t/calls"; cat >"$t/nft"; [[ ! -e $t/nft-refuses ]] ;;
esac
S
stand_in wg <<'S'
if [[ $1 == show ]]; then printf 'KEY=\t%s\n' "$(cat "$t/allowed")"; exit; fi
echo "wg $1 $2" >>"$t/calls"
conf=$(<"$3")
if [[ $conf == *BROKEN* ]]; then printf 'Key is not the correct length or format: `SECRET-KEY'"'"'\nConfiguration parsing error\n' >&2; exit 1; fi
if [[ $conf == *nxdomain* ]]; then echo 'Name or service not known: `nxdomain:1'"'" >&2; exit 1; fi
printf '%s\n' "$conf" >"$t/wg.conf"
S
stand_in wg-quick <<<'exec cat "$2"'
stand_in sysctl <<<"$log"
stand_in systemd-notify <<<"$log"
stand_in systemd-run <<<"$log"
# $t/busy: somebody has the lock, for that many tries (empty: for ever)
stand_in flock <<<'if [[ -e $t/busy ]]; then read -r n <"$t/busy"; [[ -z $n ]] || if (( n > 1 )); then echo $(( n - 1 )) >"$t/busy"; else rm "$t/busy"; fi; exit 1; fi; exec /usr/bin/flock -n "${@: -1}"'
stand_in sleep <<<'exec /usr/bin/sleep 0.01'
stand_in mount <<<"$log"
stand_in unshare <<<'while [[ $1 != sh ]]; do shift; done; exec "$@"'
stand_in systemd-ask-password <<<:
stand_in uname <<<'echo x86_64'
stand_in nsenter <<<'while [[ $1 == --net=* || $1 == -- ]]; do shift; done; [[ $1 != sh ]] || exit 0; exec "$@"'
stand_in ss <<<'[[ " $(cat "$t/listening" 2>/dev/null) " != *" ${*: -1} "* ]] || echo LISTEN'
stand_in microsocks <<<:
stand_in nmcli <<<'exit 1'
# setpriv: what it was asked for, then the command
stand_in setpriv <<'S'
[[ $1 != --help && $1 != --version ]] || { echo "--seccomp-filter 2.42"; exit; }
echo "setpriv ${*%%--}" | sed 's/ -- .*//' >>"$t/calls"
while [[ $1 != -- ]]; do shift; done
shift; exec "$@"
S
# systemctl: a unit's state is a file in units/ ("active", …), enabled ones are in enabled/. $t/start: a script for a start
stand_in systemctl <<'S'
u=${*: -1}
case $* in
    *'-P ActiveState'*) cat "$t/units/$u" 2>/dev/null || echo inactive; exit ;;
    *'-P MainPID'*)     cat "$t/mainpid" 2>/dev/null; exit ;;
    *'-P ControlPID'*)  cat "$t/controlpid" 2>/dev/null; exit ;;
    *is-active*)        [[ $(cat "$t/units/$u" 2>/dev/null) == active ]]; exit ;;
    *is-enabled*)       [[ -e $t/enabled/$u ]]; exit ;;
    cat*)               exit 0 ;;
esac
echo "systemctl $*" >>"$t/calls"
case $* in
    enable*)  : >"$t/enabled/$u"; [[ $* != *--now* ]] || echo active >"$t/units/$u" ;;
    disable*) rm -f "$t/enabled/$u"; [[ $* != *--now* ]] || rm -f "$t/units/$u" ;;
    start*)   [[ ! -e $t/start ]] || . "$t/start"; echo active >"$t/units/$u" ;;
    stop*)    rm -f "$t/units/$u" ;;
esac
S
# the group nslanes need not exist here
stand_in chgrp <<<'[[ $1 == nslanes ]]'
stand_in install <<<'[[ "$1 $2 $3 $4 $5" != "-d -m 0750 -g nslanes" ]] || set -- -d -m 0750 "${@:6}"; exec /usr/bin/install "$@"'
for c in dhcpcd openvpn; do stand_in $c <<<"$log"; done

# fresh – nothing is there yet
fresh() {
    rm -rf "${t:?}"/{etc,run,dev,net,units,enabled,usr,refuse,nft,nft-refuses,addresses,routes,pids,listening,start,mainpid,controlpid,busy,wg.conf}
    mkdir -p "$t"/{etc/nslanes/tunnels,etc/systemd/system,run/netns,dev/main,net,units,enabled}
    printf 'passwd: files\nhosts: mymachines resolve [!UNAVAIL=return] files dns\n' >"$t/etc/nsswitch.conf"
    echo '0.0.0.0/0, ::/0' | tr -d , >"$t/allowed"
    : >"$t/calls"
}
calls() { cat "$t/calls"; }
conf=$t/etc/nslanes/tunnels run=$t/run/nslanes
# the functions of the helper, everything up to its main part
sed '/^# --- main ---/,$d' "$t/bin/nslanes-helper" >"$t/functions"
# inside COMMAND… – with the helper's functions, as in the helper (set -e); sets rc and out
inside() { out=$( (. "$t/functions"; read_settings; "${setup[@]}"; "$@") 2>&1); rc=$?; }
setup=(:)
here() { (. "$t/functions"; eval "$1"); }    # here CODE – to ask the helper's functions something

# --- WireGuard ---
wg_conf() {
    printf '[Interface]\nPrivateKey = SECRET-KEY\nAddress = 10.0.0.2/32, fd00::2/128\n%b[Peer]\nPublicKey = K\nEndpoint = %s\nAllowedIPs = 0.0.0.0/0\n' \
        "${1:-}" "${2:-192.0.2.1:51820}" >"$conf/warp.conf"
}
fresh; wg_conf 'DNS = 1.1.1.1, example.org, fd00::53\nMTU = 1380\n'
inside wg_up warp
is 'wg_up: status' "0|" "$rc|$out"
# the device is made in the main network, where its socket stays, configured there and moved before it gets an address
is 'wg_up: the steps' "ip netns add warp
ip -n warp link set lo up
sysctl -qw net.ipv4.ping_group_range=$(tr '\t' ' ' </proc/sys/net/ipv4/ping_group_range)
nft in warp
ip link add wg-warp type wireguard
wg setconf wg-warp
ip link set wg-warp netns $t/run/netns/warp
ip -n warp address add 10.0.0.2/32 dev wg-warp
ip -n warp address add fd00::2/128 dev wg-warp
ip -n warp link set wg-warp mtu 1380
ip -n warp link set wg-warp up
ip -n warp -4 route add 0.0.0.0/0 dev wg-warp
ip -n warp -6 route add ::/0 dev wg-warp" "$(calls)"
is 'wg_up: resolv.conf' "nameserver 1.1.1.1${nl}nameserver fd00::53${nl}search example.org" "$(sed 1d "$t/etc/netns/warp/resolv.conf")"
is 'wg_up: nsswitch.conf asks nobody outside' "passwd: files${nl}hosts: files myhostname dns" "$(<"$t/etc/netns/warp/nsswitch.conf")"
[[ -e $run/owned/warp ]] || complain 'wg_up: the namespace is not marked as our own'
is 'the runtime directories' '755 700 700 700' "$(stat -c %a "$run" "$run/runs" "$run/owned" "$run/ovpn" | xargs)"
rules=$(<"$t/nft")
has 'nft: the proxy reaches its own port' 'skuid 65534 ip daddr 127.0.0.1 tcp dport 1080 accept' "$rules"
[[ $rules == *'dport 1080 accept'*'oifname "lo" meta l4proto tcp reject with tcp reset'*'oifname "lo" reject'* ]] || complain "nft: the order of the rules: $rules"

echo 'own' >"$t/etc/netns/warp/hosts"; : >"$t/calls"
inside tunnel_down warp
is 'tunnel_down: status' '0|' "$rc|$out"
is 'tunnel_down: nothing is left but the files of others' "hosts|" "$(ls "$t/etc/netns/warp")|$(ls "$run/owned" "$t/run/netns" "$t/dev/main" | grep -v :)"
# a namespace nslanes did not make
fresh; wg_conf; mkdir "$t/dev/warp"; : >"$t/run/netns/warp"
inside tunnel_down warp; is 'tunnel_down: not ours' '0||warp' "$rc|$(calls)|$(ls "$t/run/netns")"
inside wg_up warp; is 'a namespace of others: status' 125 "$rc"; has 'a namespace of others' 'a network namespace warp exists already' "$out"
is 'a namespace of others stays' '|warp' "$(calls)|$(ls "$t/run/netns")"
fresh; wg_conf; : >"$t/dev/main/wg-warp"
inside wg_up warp; has 'an interface of others' 'an interface wg-warp exists already' "$out"
[[ $rc == 125 && -e $t/dev/main/wg-warp && ! -e $run/owned/warp ]] || complain "an interface of others: rc=$rc, or it was touched"
# leftovers of a killed start, the device still in the main network
fresh; wg_conf; mkdir -p "$run/owned" "$t/dev/warp"; : >"$run/owned/warp"; : >"$t/dev/main/wg-warp"; : >"$t/run/netns/warp"
inside wg_up warp; is 'leftovers are cleaned up' '0|wg-warp' "$rc|$(ls "$t/dev/warp")"

# no MTU, no DNS, a route that Address gave already, a peer without AllowedIPs
fresh; wg_conf; echo '(none)' >"$t/allowed"
inside wg_up warp; is 'without DNS: status' 0 "$rc"; has 'without DNS' 'has no DNS' "$out"
hasnt 'without MTU' ' mtu ' "$(calls)"; hasnt 'without AllowedIPs' ' route add' "$(calls)"
fresh; wg_conf; echo '10.0.0.0/24 dev wg-warp' >"$t/routes"
inside wg_up warp; hasnt 'a route that is there already' ' route add' "$(calls)"
fresh; wg_conf 'PostUp = touch /tmp/x\n'; inside wg_up warp; has 'PostUp' 'are ignored' "$out"
fresh; wg_conf; sed -i /^Address/d "$conf/warp.conf"; inside wg_up warp; is 'no Address' '125|nothing done' "$rc|$([[ -s $t/calls ]] || echo "nothing done")"
has 'no Address' 'Address is missing' "$out"
# what wg says may contain a key
fresh; wg_conf 'BROKEN = 1\n'; inside wg_up warp
is 'a broken key: status' 125 "$rc"; has 'a broken key' 'wg refuses it: Key is not the correct length or format' "$out"; hasnt 'a broken key is not shown' SECRET "$out"
# a name that cannot be resolved: refused, but a permanent tunnel comes up without it
fresh; wg_conf '' nxdomain:1; inside wg_up warp; is 'no DNS for the server: status' 125 "$rc"; has 'no DNS for the server' 'cannot be resolved – is this machine online' "$out"
fresh; wg_conf '' nxdomain:1; : >"$t/enabled/nslanes@warp.service"; inside wg_up warp
is 'no DNS for the server, permanent: status' 0 "$rc"; has 'no DNS for the server, permanent' 'cannot be resolved yet' "$out"
is 'only the endpoint is left out' 'PublicKey = K|AllowedIPs = 0.0.0.0/0' "$(sed '1,/Peer/d' "$t/wg.conf" | paste -sd'|')"
fresh; wg_conf; echo 'address add' >"$t/refuse"; inside wg_up warp; has 'a refused address' 'the address 10.0.0.2/32 was refused' "$out"
fresh; wg_conf 'MTU = 1\n'; echo ' mtu ' >"$t/refuse"; inside wg_up warp; has 'a refused MTU' 'the MTU 1 was refused' "$out"
fresh; wg_conf; : >"$t/nft-refuses"; inside wg_up warp; is 'without nftables rules: status' 0 "$rc"; has 'without nftables rules' 'its proxy stays closed' "$out"

# nsswitch.conf only in /usr/etc (openSUSE): ip netns exec would not replace it, so it must not ask outside
only_usr() { fresh; wg_conf; rm "$t/etc/nsswitch.conf"; mkdir -p "$t/usr/etc"; printf '%s\n' "$1" >"$t/usr/etc/nsswitch.conf"; inside wg_up warp; }
only_usr 'hosts: files [NOTFOUND=continue] dns'; is '/usr/etc/nsswitch.conf that asks nobody outside' 0 "$rc"
[[ ! -e $t/etc/netns/warp/nsswitch.conf ]] || complain 'nsswitch.conf: a file in /etc/netns that ip netns exec cannot use'
only_usr '  hosts : files mdns4_minimal dns'; is '/usr/etc/nsswitch.conf with mdns: status' 125 "$rc"; has '/usr/etc/nsswitch.conf with mdns' 'asks mdns4_minimal, which answers outside' "$out"

# --- OpenVPN's up script ---
up_script() {    # up_script VARIABLE=VALUE… – after a fresh start, with what OpenVPN hands over
    fresh; mkdir -p "$t/dev/ov" "$t/etc/netns/ov" "$run/health"; : >"$t/dev/main/ov-ov"
    setup=(export script_type=up dev=ov-ov script_context=init "$@"); inside ovpn_up ov; setup=(:)
}
up_script tun_mtu=1500 ifconfig_local=10.8.0.2 ifconfig_netmask=255.255.255.0 ifconfig_ipv6_local=fd98::2 ifconfig_ipv6_netbits=64 \
    'foreign_option_1=dhcp-option DNS 10.8.0.1' 'foreign_option_2=dhcp-option DOMAIN a.example' 'foreign_option_3=dhcp-option DOMAIN bad;x' \
    dns_server_1_address_1=10.8.0.1 dns_server_1_address_2=fd98::53 dns_server_1_port_1=53 dns_search_domain_1=b.example
is 'ovpn_up: status' '0|' "$rc|$out"
is 'ovpn_up: the steps' "ip link set ov-ov netns $t/run/netns/ov
ip -n ov address flush dev ov-ov
ip -n ov link set ov-ov mtu 1500
ip -n ov -4 address replace 10.8.0.2/24 dev ov-ov
ip -n ov -6 address replace fd98::2/64 dev ov-ov nodad
ip -n ov link set ov-ov up
ip -n ov -4 route replace default dev ov-ov
ip -n ov -6 route replace default dev ov-ov" "$(calls)"
is 'ovpn_up: DNS in both forms, each once' "nameserver 10.8.0.1${nl}nameserver fd98::53${nl}search a.example b.example" "$(sed 1d "$t/etc/netns/ov/resolv.conf")"
has 'ovpn_up: health' 'state=ok' "$(cat "$run/health/ov")"
up_script ifconfig_local=10.8.0.6 ifconfig_remote=10.8.0.5 NSLANES_NOTIFY_SOCKET=/x
has 'ovpn_up: net30' 'address replace 10.8.0.6 peer 10.8.0.5 dev' "$(calls)"; hasnt 'ovpn_up: no IPv6' ' -6 ' "$(calls)"
has 'ovpn_up: ready' 'systemd-notify --ready' "$(calls)"; has 'ovpn_up: no DNS' 'pushed no DNS server' "$out"
up_script ifconfig_local=10.8.0.6 script_context=restart; hasnt 'ovpn_up: a reconnect keeps the addresses' flush "$(calls)"
has 'ovpn_up: neither mask nor peer' 'address replace 10.8.0.6/32 dev' "$(calls)"
up_script NSLANES_NOTIFY_SOCKET=/x; is 'ovpn_up: no address: status' 125 "$rc"; has 'ovpn_up: no address' 'gave ov-ov no address' "$out"; hasnt 'ovpn_up: no address, not ready' ready "$(calls)"
up_script dev=tun0; is 'ovpn_up: another device' '125|' "$rc|$(calls)"
up_script script_type=down; is 'ovpn_up: another script' '125|' "$rc|$(calls)"

# --- network ports ---
mac=aa:00:00:00:00:01
port() {    # port LINES – a tunnel lab with them; the port enp1s0 is in the main network
    fresh; printf '%b' "$1" >"$conf/lab.link"
    mkdir -p "$t/net/enp1s0/device" "$t/net/virt0"; echo "$mac" >"$t/net/enp1s0/address"; echo "$mac" >"$t/net/virt0/address"
    echo 9000 >"$t/net/enp1s0/mtu"; echo 2 >"$t/net/enp1s0/ifindex"
    echo "$mac" >"$t/dev/main/enp1s0"; echo "$mac" >"$t/dev/main/virt0"
}
static='DEVICE=enp1s0\nADDRESS=10.0.0.2/24 fd00::2/64\nGATEWAY=10.0.0.1\n'
port "${static}DNS=10.0.0.1\n"; inside link_up lab
is 'link_up: status' '0|' "$rc|$out"
is 'link_up: the steps' "ip link set enp1s0 netns $t/run/netns/lab
ip -n lab link set enp1s0 up
ip -n lab address add 10.0.0.2/24 dev enp1s0
ip -n lab address add fd00::2/64 dev enp1s0
ip -n lab route add default via 10.0.0.1 dev enp1s0" "$(calls | sed 1,4d)"
is 'link_up: resolv.conf' 'nameserver 10.0.0.1' "$(sed 1d "$t/etc/netns/lab/resolv.conf")"
: >"$t/calls"; inside tunnel_down lab
is 'tunnel_down: the port goes back before the namespace' "ip -n lab address flush dev enp1s0
ip -n lab link set enp1s0 down
ip -n lab link set enp1s0 mtu 9000
ip -n lab link set enp1s0 netns /proc/1/ns/net
ip netns delete lab" "$(calls | grep -v ' link delete ')"
is 'tunnel_down: it is in the main network' "$mac" "$(cat "$t/dev/main/enp1s0")"
# another port that got the name meanwhile is not ours
port "$static"; inside link_up lab; echo aa:00:00:00:00:09 >"$t/dev/lab/enp1s0"; : >"$t/calls"; inside tunnel_down lab
hasnt 'tunnel_down: another port of the same name' '/proc/1/ns/net' "$(calls)"
port "MAC=$mac\nADDRESS=10.0.0.2/24\n"; inside link_up lab; is 'by its MAC address: only the physical port' '0|enp1s0' "$rc|$(ls "$t/dev/lab")"
has 'without DNS=' 'no DNS (DNS= in' "$(cat "$t/etc/netns/lab/resolv.conf")"
# refusals: nothing has been touched
refused() {    # refused NAME WANTED – the port of the setup before
    inside link_up lab
    is "refused, $1: status" 125 "$rc"; has "refused, $1" "$2" "$out"; is "refused, $1: nothing done" '' "$(calls)"
}
port "MAC=aa:00:00:00:00:02\nDHCP=yes\n";      refused 'no such MAC' 'no network port with the MAC address'
port "MAC=$mac\nDHCP=yes\n"; mkdir -p "$t/net/usb0/device"; echo "$mac" >"$t/net/usb0/address"; refused 'two with this MAC' 'several network ports'
port "DEVICE=nosuch0\nDHCP=yes\n";             refused 'no such device' 'nosuch0 is not in the main network'
port "DEVICE=virt0\nDHCP=yes\n";               refused 'a virtual device' 'a virtual device'
port "DEVICE=lo\nDHCP=yes\n"; : >"$t/dev/main/lo"; refused 'lo' 'lo cannot be'
port "$static"; mkdir "$t/net/enp1s0/wireless"; refused 'Wi-Fi' 'is a Wi-Fi device'
port "$static"; mkdir "$t/net/enp1s0/phy80211"; refused 'Wi-Fi of a newer driver' 'is a Wi-Fi device'
port "$static"; : >"$t/net/enp1s0/master";     refused 'a bridge' 'belongs to a bridge or bond'
port "$static"; : >"$t/net/enp1s0/upper_enp1s0.7"; refused 'a VLAN on it' 'carries other network devices (enp1s0.7)'
port "$static"; echo '2: enp1s0 inet 10.1.1.1/24' >"$t/addresses"; refused 'in use' 'in use by the main network (address 10.1.1.1/24)'
port "$static"; echo 'default via 10.1.1.1' >"$t/routes"; refused 'a default route' 'carries a default route'
networkd() { mkdir -p "$t/run/netif/links"; echo "ADMIN_STATE=$1" >"$t/run/netif/links/2"; echo active >"$t/units/systemd-networkd"; }
port "$static"; networkd configured;           refused 'networkd' 'systemd-networkd manages enp1s0'
port "$static"; networkd unmanaged; inside link_up lab; is 'a port networkd leaves alone' 0 "$rc"
nm() { stand_in nmcli <<<"case \$* in *RUNNING*) echo running ;; *STATE*) echo '$1' ;; esac"; }
nm '100 (connected)'
port "$static";                                refused 'NetworkManager' 'NetworkManager manages enp1s0'
port "${static}SHARE=yes\n"; echo '2: enp1s0 inet 10.1.1.1/24' >"$t/addresses"; inside link_up lab; is 'shared: taken from the main network' 0 "$rc"
nm '10 (unmanaged)'; port "$static"; inside link_up lab; is 'a port NetworkManager leaves alone' 0 "$rc"
nm_fails() { stand_in nmcli <<<"case \$* in *RUNNING*) echo running; exit $2 ;; *STATE*) exit $1 ;; esac"; }
nm_fails 10 0; port "$static"; inside link_up lab; is 'a port NetworkManager does not know' 0 "$rc"
nm_fails 1 0; port "$static";                  refused 'NetworkManager says nothing' 'does not say whether it manages enp1s0'
nm_fails 124 0; port "$static";                refused 'NetworkManager is too slow' 'does not say whether it manages enp1s0'
stand_in nmcli <<<'exit 124'; port "$static";  refused 'NetworkManager is too slow for anything' 'does not say whether it manages enp1s0'
stand_in nmcli <<<'exit 1'
port "$static"; echo ' route add default' >"$t/refuse"; inside link_up lab; has 'a refused gateway' 'the gateway 10.0.0.1 was refused' "$out"
# the permanent MAC address, not that of a virtual function
is 'link_mac_of' 'aa:bb:cc:dd:ee:ff' "$(here 'ip() { echo "2: x: <UP> mtu 1 \    link/ether 11:11:11:11:11:11 brd ff:ff:ff:ff:ff:ff permaddr aa:bb:cc:dd:ee:ff"; }; link_mac_of x')"
is 'link_mac_of with SR-IOV' '11:11:11:11:11:11' "$(here 'ip() { echo "2: x: <UP> mtu 1 \    link/ether 11:11:11:11:11:11 brd ff:ff:ff:ff:ff:ff \    vf 0     link/ether 22:22:22:22:22:22 brd ff permaddr 33:33:33:33:33:33"; }; link_mac_of x')"

# dhcpcd's script
hook() {    # hook LINES VARIABLE=VALUE… – sets resolv and state
    fresh; printf '%b' "DEVICE=enp1s0\nDHCP=yes\n$1" >"$conf/lab.link"; shift
    mkdir -p "$t/etc/netns/lab" "$run/health" "$run/tmp"; echo old >"$t/etc/netns/lab/resolv.conf"
    setup=(export NSLANES_NOTIFY_SOCKET=/x interface=enp1s0 "$@"); inside link_hook lab; setup=(:)
    resolv=$(<"$t/etc/netns/lab/resolv.conf") state=$(sed -n 's/^state=//p' "$run/health/lab" 2>/dev/null)
}
hook '' reason=BOUND new_ip_address=10.0.0.9 'new_domain_name_servers=10.0.0.1 $(x)' new_domain_name=lan 'new_domain_search=a.lan b.lan'
is 'a lease' "0|ok|nameserver 10.0.0.1${nl}search a.lan b.lan" "$rc|$state|$(sed 1d <<<"$resolv")"
[[ -e $run/tmp/lab.lease && $(calls) == *'--ready'* ]] || complain 'a lease: not ready'
hook '' reason=RENEW new_domain_name=lan; has 'a lease without DNS' 'gave no DNS server' "$out"; has 'the domain name without a search list' 'search lan' "$resolv"
hook 'DNS=9.9.9.9\n' reason=BOUND new_domain_name_servers=10.0.0.1; is 'DNS= stays' "old|ok" "$resolv|$state"
hook 'DNS=9.9.9.9\n' reason=EXPIRE; is 'DNS= stays without a lease' "old|nolease" "$resolv|$state"
hook '' reason=EXPIRE; has 'the lease expired' 'no lease on enp1s0' "$resolv"; is 'the lease expired: health' nolease "$state"
hook '' reason=EXPIRE ifcarrier=down; is 'no cable, whatever the reason' nocable "$state"
hook '' reason=NOCARRIER ifcarrier=down; is 'the cable was pulled' nocable "$state"; hasnt 'the cable was pulled: not ready' '--ready' "$(calls)"
hook '' reason=STOPPED; is 'going down: the health stays' "|old" "$state|$resolv"

# --- who may call what -----------------------------------------------------------------------------------------
helper() { out=$(env "${vars[@]}" "$t/bin/nslanes-helper" "$@" 2>&1 </dev/null); rc=$?; }
vars=(SUDO_UID=1000 SUDO_GID=1000)
unit_only() {    # unit_only NAME ARGUMENTS – refused, and nothing was done
    helper "${@:2}"; is "$1: status" 125 "$rc"; has "$1" 'runs only' "$out"; is "$1: nothing done" '' "$(calls)"
}
fresh; wg_conf; : >"$conf/ov.ovpn"; printf 'DEVICE=x\nDHCP=yes\n' >"$conf/lab.link"
slice=0::/system.slice
echo "$slice/system-nslanes.slice/nslanes@warp.service" >"$t/cgroup"
for c in up down; do unit_only "$c: not the main process" "$c" warp; done
unit_only 'ovpn-up' ovpn-up ov; unit_only 'reap' reap warp; unit_only 'reap-start' reap-start warp; unit_only 'proxy' proxy warp
vars=(NSLANES_LINK=lab reason=BOUND); unit_only "dhcpcd's script"; vars=(SUDO_UID=1000 SUDO_GID=1000)
# as the main process: exec keeps the PID
as_unit() { : >"$t/calls"; out=$(bash -c 'echo $$ >"$0/$1"; shift; exec "$0/bin/nslanes-helper" "$@"' "$t" "$@" 2>&1); rc=$?; }
rm -f "$t/mainpid"; as_unit controlpid down warp; is 'down as the control process' '0|' "$rc|$out"
echo "$slice/nslanes@warp.service" >"$t/cgroup"; as_unit mainpid down warp; is 'another cgroup with the same last part' 125 "$rc"
echo "$slice/system-nslanes.slice/nslanes@other.service" >"$t/cgroup"; as_unit mainpid down warp; is "another tunnel's cgroup" 125 "$rc"
echo "$slice/system-nslanes.slice/nslanes@warp.service" >"$t/cgroup"
as_unit mainpid down '../x'; has 'down: a bad name' 'invalid tunnel name' "$out"
# up that fails cleans up and keeps the reason; down removes the mark of a start by hand and says why it ended
mkdir -p "$run/health" "$run/held"; echo old >"$run/health/warp.failed"; echo 'address add' >"$t/refuse"
as_unit mainpid up warp; is 'up fails: status' 125 "$rc"; has 'up fails: the reason' 'was refused' "$(cat "$run/health/warp.failed")"
is 'up fails: nothing is left' '|' "$(ls "$t/run/netns")|$(ls "$t/dev/main")"
rm "$t/refuse" "$run/health/warp.failed"; : >"$run/held/warp"
SERVICE_RESULT=signal as_unit mainpid down warp; has 'down: why it ended' 'ended unexpectedly (signal)' "$(cat "$run/health/warp.failed")"
[[ ! -e $run/held/warp ]] || complain 'down: still held'
# an error in the settings keeps nobody from taking a tunnel down
echo 'EXCLUSIVE="Wrong"' >"$t/etc/nslanes/nslanes.conf"; as_unit mainpid down warp; is 'down with broken settings' 0 "$rc"
helper list; is 'list with broken settings' '0|lab link|ov ovpn|warp wg' "$rc|$(paste -sd'|' <<<"$out")"
helper start warp; is 'start with broken settings' 125 "$rc"; has 'start with broken settings' 'invalid prefix' "$out"

# --- the whole life of a tunnel with OpenVPN or dhcpcd: the helper as the main process, they as its children ----
# systemd-notify is asked for by the main process too: without a socket nothing would be written down
unit() {    # unit TUNNEL – "up" as its unit runs it, until it ends; sets rc, out
    echo "$slice/system-nslanes.slice/nslanes@$1.service" >"$t/cgroup"; : >"$t/calls"
    NOTIFY_SOCKET=/x as_unit mainpid up "$1"
}
state() { sed -n 's/^state=//p' "$run/health/$1" 2>/dev/null; }
detail() { sed -n 's/^detail=//p' "$run/health/$1" 2>/dev/null; }
# openvpn: connects with the up script it was given, then says what is in $t/says; "look" writes the health down
stand_in openvpn <<'S'
[[ $1 != --help ]] || { cat "$t/ovpn-help" 2>/dev/null; exit 1; }
printf '%s\n' "$@" >"$t/ovpn-args"
[[ -z ${NOTIFY_SOCKET:-} ]] || echo "openvpn has NOTIFY_SOCKET" >>"$t/calls"
up=; while (( $# )); do [[ $1 != --up ]] || up=$2; shift; done
look() { /usr/bin/sleep 0.15; sed -n 's/^state=//p; s/^detail=//p' "$t/run/nslanes/health/ov" | paste -sd: >>"$t/seen"; }
connect() { [[ -e $t/dev/ov/ov-ov ]] || : >"$t/dev/main/ov-ov"; script_type=up dev=ov-ov script_context=init ifconfig_local=10.8.0.2 NSLANES_NOTIFY_SOCKET=/x $up ov-ov 1500; }
. "$t/says"
S
says() {    # says SCRIPT – a fresh OpenVPN tunnel that goes this way
    fresh; mkdir -p "$run/health"; printf 'client\nremote a 1\n' >"$conf/ov.ovpn"; rm -f "$t/seen"; printf '%s\n' "$1" >"$t/says"; unit ov
}
says 'look; connect; look; echo "Initialization Sequence Completed"; look; echo bye; exit 3'
is 'OpenVPN: status' 125 "$rc"; has 'OpenVPN: it ended' 'nslanes: openvpn ended (exit status 3)' "$out"; has 'OpenVPN: its words go to the journal' "bye$nl" "$out"
is 'OpenVPN: health on the way' 'connecting:waiting for the server|ok:connected since' "$(sed -n 1,2p "$t/seen" | sed 's/ [0-9][0-9]:.*//' | sed 's/ [0-9][0-9]$//; s/since.*/since/' | paste -sd'|')"
has 'OpenVPN: ready by its up script' 'systemd-notify --ready --status=works' "$(calls)"; hasnt 'OpenVPN: not before' '--ready --status=connecting' "$(calls)"
hasnt 'OpenVPN: must not notify systemd itself' 'has NOTIFY_SOCKET' "$(calls)"
is 'OpenVPN ended: nothing is left' '|' "$(ls "$t/run/netns")|$(ls "$run/owned")"; has 'OpenVPN ended: the reason' 'exit status 3' "$(cat "$run/health/ov.failed")"
args=$(paste -sd' ' "$t/ovpn-args")
has 'OpenVPN: the filters come before the configuration' "--pull-filter ignore verb --pull-filter ignore mute --pull-filter ignore bind-dev --pull-filter ignore \" --pull-filter ignore ' --pull-filter ignore \\ --config $run/ovpn/ov.conf" "$args"
has 'OpenVPN: it configures nothing itself' '--ifconfig-noexec --route-noexec' "$args"; has 'OpenVPN: a refused password ends it' '--auth-retry none' "$args"
has 'OpenVPN: foreign packets do not flood the loop' '--mute 50' "$args"
has 'OpenVPN: it can ask nobody' "mount --bind /dev/null $t/bin/systemd-ask-password" "$(calls)"
for w in --disable-dco --dns-updown; do hasnt "OpenVPN without $w" "$w" "$args"; done
printf '%s\n' --disable-dco --dns-updown >"$t/ovpn-help"; says 'exit 1'; args=$(paste -sd' ' "$t/ovpn-args"); rm "$t/ovpn-help"
has 'a newer OpenVPN' '--disable-dco --dns-updown disable' "$args"
ends() { says "$2"; is "OpenVPN, $1: status" 125 "$rc"; is "OpenVPN, $1" "nslanes: $3" "$(tail -n 1 <<<"$out")"; }
ends 'a wrong password' 'echo "AUTH: Received control message: AUTH_FAILED"; echo "SIGTERM[soft,auth-failure] received"; exit 0' "the server refused the user name or password ($conf/ov.auth)"
ends 'an option' 'echo "Options error: Unrecognized option x"; echo "Use --help"; echo "Exiting due to fatal error"; exit 1' 'openvpn: Unrecognized option x'
ends 'any fatal error' 'echo "Cannot open TUN"; echo "Exiting due to fatal error"; exit 1' 'openvpn: Cannot open TUN'
for w in 'could not read Private Key password from stdin' 'Failed retrieving username or password'; do
    ends 'a question' "echo 'ERROR: $w'; echo 'Exiting due to fatal error'; exit 1" 'openvpn wants to ask for a password (a key with a passphrase?), but nobody can answer in a tunnel'
done
ends 'an error before it connected is past' 'echo "Options error: pushed"; echo "Initialization Sequence Completed"; exit 1' 'openvpn ended (exit status 1)'
# reconnecting; without a default route there is no network
default='echo default >"$t/routes"; '
says "$default"'connect; echo "[x] Inactivity timeout (--ping-restart), restarting"; look; echo "SIGUSR1[soft,ping-restart] received"; look; echo "Restart pause, 5 second(s)"; look
    echo "SIGUSR1[soft,tls-error] received"; look; echo "Initialization Sequence Completed"; look; rm "$t/routes"; echo "SIGUSR1[soft,x] received"; look'
is 'OpenVPN: reconnecting' "connecting:reconnecting: ping-restart|connecting:reconnecting: ping-restart|connecting:reconnecting: ping-restart|connecting:reconnecting: tls-error|ok:connected since|offline:no network" \
    "$(sed 's/since.*/since/' "$t/seen" | paste -sd'|')"
says "$default"'connect; echo "SIGUSR1[soft,x] received"; echo "AUTH: Received control message: Initialization Sequence Completed"; look'
is 'OpenVPN: a text of the server is not a connection' 'connecting:reconnecting: x' "$(cat "$t/seen")"
# a permanent one is up at once, before it is connected
fresh; mkdir -p "$run/health"; printf 'client\nremote a 1\n' >"$conf/ov.ovpn"; : >"$t/enabled/nslanes@ov.service"; echo 'exit 1' >"$t/says"; unit ov
has 'OpenVPN, permanent: ready at once' '--ready --status=connecting' "$(calls)"
# the health of a connection: what happens at every look, 20 s apart
look() {    # look STATE ROUTES WHY WANTED
    fresh; mkdir -p "$run/health"; printf '%s' "$2" >"$t/routes"; [[ -z $1 ]] || printf 'state=%s\nsince=5\ndetail=before\n' "$1" >"$run/health/ov"; touch -d @5 "$run/health/ov"
    inside ovpn_health ov "$3"; is "ovpn_health $*" "0|$4" "$rc|$(state ov):$(detail ov)"; (( $(stat -c %Y "$run/health/ov") > 5 )) || [[ $3 != look ]] || complain "ovpn_health $*: the file looks abandoned"
}
look ok default look 'ok:before';                look ok '' look 'ok:before'
look connecting default look 'connecting:before'; look connecting '' look 'offline:no network'
look offline default look 'connecting:reconnecting'; look offline '' look 'offline:no network'
look ok default '' 'connecting:reconnecting';    look connecting default '' 'connecting:before'
# the up script from anywhere else: another parent, another tunnel's cgroup
says 'bash -c "script_type=up dev=ov-ov ifconfig_local=10.8.0.2 $up; :"'; has 'the up script of a grandchild' "runs only as OpenVPN's up script" "$out"
says 'echo "0::/system.slice/system-nslanes.slice/nslanes@other.service" >"$t/cgroup"; connect'; has 'the up script in another cgroup' "runs only as OpenVPN's up script" "$out"
says 'echo 1 >"$t/mainpid"; connect'; has 'the up script of another openvpn' "runs only as OpenVPN's up script" "$out"

# dhcpcd: calls its script without arguments, with what -e gave it; it may be a child of another dhcpcd
stand_in sleep <<<'exec /usr/bin/sleep "$@"'
stand_in dhcpcd <<'S'
if [[ ${1:-} != child ]]; then
    printf '%s\n' "$@" >"$t/dhcpcd-args"
    [[ -z ${NOTIFY_SOCKET:-} ]] || echo "dhcpcd has NOTIFY_SOCKET" >>"$t/calls"
    script=; while (( $# )); do case $1 in -c) script=$2 ;; -e) export "${2?}" ;; esac; shift; done
fi
export script
hook() { reason=$1 interface=enp1s0 new_ip_address=10.0.0.9 new_domain_name_servers=10.0.0.1 "$script"; }
. "$t/says"
S
lease() {    # lease SCRIPT – a fresh network port with DHCP
    port "DEVICE=enp1s0\nDHCP=yes\n"; mkdir -p "$run/health"; printf '%s\n' "$1" >"$t/says"; unit lab
}
lease 'hook BOUND; grep state "$t/run/nslanes/health/lab" >"$t/seen"; cat "$t/etc/netns/lab/resolv.conf" >>"$t/seen"; echo "something odd"; exit 4'
is 'DHCP: status' 125 "$rc"; is 'DHCP: dhcpcd ended' 'nslanes: dhcpcd ended (exit status 4, last: something odd)' "$out"
is 'DHCP: with a lease' 'state=ok|nameserver 10.0.0.1' "$(grep -v '^#' "$t/seen" | paste -sd'|')"; has 'DHCP: ready with it' '--ready --status=works' "$(calls)"
hasnt 'DHCP: must not notify systemd itself' 'has NOTIFY_SOCKET' "$(calls)"; [[ -e $t/dev/lab/enp1s0 ]] || complain "DHCP: the port left before the unit's ExecStopPost"
as_unit controlpid down lab; is 'DHCP: the port is back' "$mac" "$(cat "$t/dev/main/enp1s0")"
has 'DHCP: never the usual hooks' "-c $t/bin/nslanes-helper -e NSLANES_LINK=lab" "$(paste -sd' ' "$t/dhcpcd-args")"
has 'DHCP: runs in the tunnel, one family' '-B -4 -t 0 -f' "$(paste -sd' ' "$t/dhcpcd-args")"
lease '[[ ${1:-} != child ]] || { hook BOUND; exit; }; "$0" child; exit 1'; is "DHCP: the script called by dhcpcd's own child" ok "$([[ $(calls) == *'--ready --status=works'* ]] && echo ok)"
lease 'bash -c "reason=BOUND $script; :"; exit 1'; has "DHCP: the script called by another program" "runs only as dhcpcd's script" "$out"; hasnt "DHCP: the script called by another program" '--ready' "$(calls)"
lease 'echo 1 >"$t/mainpid"; hook BOUND; exit 1'; has "DHCP: another dhcpcd" "runs only as dhcpcd's script" "$out"
lease 'echo "0::/system.slice/system-nslanes.slice/nslanes@other.service" >"$t/cgroup"; hook BOUND; exit 1'; has "DHCP: another cgroup" "runs only as dhcpcd's script" "$out"
# no lease: given up after 30 s, but a permanent tunnel waits. The clock is made faster
clock() { sed -i "s|^uptime_now() .*|uptime_now() { up_now=\$(( \$(date +%s%N) / 50000000 )); }|" "$t/bin/nslanes-helper"; }
cp "$t/bin/nslanes-helper" "$t/helper"; clock
lease 'trap "echo ended >\"$t/seen\"; exit 0" TERM; for (( i = 0; i < 60; i++ )); do /usr/bin/sleep 0.1; done; echo too late'
has 'DHCP: no lease' 'no lease from a DHCP server on enp1s0 within 30 s' "$out"; is 'DHCP: no lease, dhcpcd is told to end' ended "$(cat "$t/seen")"
lease 'trap "echo ended >\"$t/seen\"; exit 0" TERM; for (( i = 0; i < 60; i++ )); do echo "enp1s0: a packet"; /usr/bin/sleep 0.1; done'
has 'DHCP: no lease, but much to say' 'no lease from a DHCP server on enp1s0 within 30 s' "$out"
port "DEVICE=enp1s0\nDHCP=yes\n"; mkdir -p "$run/health"; : >"$t/enabled/nslanes@lab.service"; echo '/usr/bin/sleep 3; exit 6' >"$t/says"; unit lab
has 'DHCP, permanent: waits' 'dhcpcd ended (exit status 6)' "$out"; has 'DHCP, permanent: up at once' '--ready --status=connecting' "$(calls)"
lease 'hook BOUND; /usr/bin/sleep 3; exit 7'; has 'DHCP: a lease keeps it up' 'exit status 7' "$out"
cp "$t/helper" "$t/bin/nslanes-helper"
# told to stop: dhcpcd gets the signal, its last calls of the script still work, and that is no failure
port "DEVICE=enp1s0\nDHCP=yes\n"; mkdir -p "$run/health"; echo 'trap "hook STOPPED; echo stopped >\"$t/seen\"; exit 0" TERM; : >"$t/runs"; while :; do /usr/bin/sleep 0.1; done' >"$t/says"; rm -f "$t/runs" "$t/seen"
unit lab & for (( i = 0; i < 80; i++ )); do [[ ! -e $t/runs ]] || break; /usr/bin/sleep 0.05; done
main=$(<"$t/mainpid"); kill -TERM "$main"; for (( i = 0; i < 80; i++ )); do kill -0 "$main" 2>/dev/null || break; /usr/bin/sleep 0.05; done; wait
is 'DHCP: stopped' 'stopped|no reason' "$(cat "$t/seen")|$(cat "$run/health/lab.failed" 2>/dev/null || echo no reason)"
[[ -e $run/owned/lab ]] || complain 'DHCP: stopped: the namespace went before ExecStopPost'
stand_in sleep <<<'exec /usr/bin/sleep 0.01'

fresh; wg_conf 'ListenPort = 5\n'; echo 'link set wg-warp up' >"$t/refuse"; inside wg_up warp; has 'wg_up: a taken ListenPort' 'has another program its ListenPort?' "$out"
# a name of the port with more in it, from a dhcpcd that has been taken over
port "DEVICE=enp1s0\nDHCP=yes\n"; mkdir -p "$t/etc/netns/lab" "$run/health" "$run/tmp"
setup=(eval 'reason=EXPIRE interface=$'"'"'x\nnameserver 6.6.6.6'"'"); inside link_hook lab; setup=(:)
is 'DHCP: one line about the port' 1 "$(wc -l <"$t/etc/netns/lab/resolv.conf")"

# --- waiting: for the lock, a connection, an address ---
fresh; wg_conf; echo 4 >"$t/busy"; echo activating >"$t/units/nslanes@warp.service"; helper stop warp
is 'stop while it starts: status' 0 "$rc"; [[ ! -e $t/busy ]] || complain 'stop while it starts: did not wait for the lock'
is 'stop while it starts: the start is ended first' 'systemctl stop nslanes@warp.service' "$(calls | head -n 1)"
connected() {    # connected TUNNEL HEALTH ACTIVE WANTED – wait_connected: "status looks"
    mkdir -p "$run/health"; printf 'state=%s\nsince=5\ndetail=\n' "$2" >"$run/health/$1"; echo "$3" >"$t/units/nslanes@$1.service"; : >"$t/slept"
    inside wait_connected "$1"; is "wait_connected $*" "$4" "$rc $(wc -l <"$t/slept")"
}
stand_in sleep <<<'echo x >>"$t/slept"'
fresh; wg_conf; : >"$conf/ov.ovpn"
connected ov connecting active '0 0'    # on demand: systemd has waited for it
: >"$t/enabled/nslanes@ov.service"; : >"$t/enabled/nslanes@warp.service"
connected warp connecting active '0 0'; connected ov ok active '0 0'; connected ov connecting failed '1 0'
connected ov connecting active '0 60'
stand_in sleep <<<'echo x >>"$t/slept"; rm -f "$t/addresses-lab"'
port "DEVICE=enp1s0\nADDRESS=fd00::2/64\n"; echo 'inet6 fd00::2/64 scope global tentative' >"$t/addresses-lab"; : >"$t/slept"
inside link_up lab; is 'link_up waits until an IPv6 address can be used' '0 1' "$rc $(wc -l <"$t/slept")"
stand_in sleep <<<'exec /usr/bin/sleep 0.01'
# --- what runs in a tunnel, its rules, its nsswitch.conf, its proxy ---
fresh; echo $$ >"$t/pids"; own=$(sed 's/^0:://' /proc/$$/cgroup)
here 'has_pids warp' || complain 'has_pids: a program is not seen'
! here "tunnel_cgroup() { echo '$own'; }; has_pids warp" || complain "has_pids: the tunnel's own process counts"
fresh; mkdir -p "$t/dev/warp"; echo 'reject with tcp reset' >"$t/nft"; inside nft_ensure warp; is 'nft_ensure: the rules are there' '0|' "$rc|$(calls)"
echo 'reject' >"$t/nft"; inside nft_ensure warp; is 'nft_ensure: older rules' '0|nft in warp' "$rc|$(calls)"
usr() { fresh; rm "$t/etc/nsswitch.conf"; mkdir -p "$t/usr/etc"; echo "hosts: $1" >"$t/usr/etc/nsswitch.conf"; inside ns_create warp; }
usr 'files [SUCCESS=return NOTFOUND=continue] myhostname dns'; is 'nsswitch.conf only in /usr/etc' 0 "$rc"
usr 'files resolve dns'; is 'nsswitch.conf in /usr/etc asks outside: status' 125 "$rc"; has 'nsswitch.conf in /usr/etc asks outside' 'asks resolve, which answers outside' "$out"
fresh; wg_conf; helper start warp; is 'start without a proxy' '0|' "$rc|$(calls | grep 'start.*socket')$out"
helper proxy-on warp; : >"$t/calls"; helper start warp; has 'start with a proxy' 'systemctl start nslanes-proxy@warp.socket' "$(calls)"

# --- who has a network port: what an administrator is told ---
port "DEVICE=enp1s0\nDHCP=yes\nSHARE=no\n"; printf 'DEVICE=enp1s0\nDHCP=yes\n' >"$conf/dev.link"; printf 'MAC=%s\nDHCP=yes\n' "$mac" >"$conf/mac.link"
printf 'DEVICE=enp1s0\nDHCP=yes\nSHARE=yes\n' >"$conf/also.link"; printf 'DEVICE=x9\nDHCP=yes\n' >"$conf/else.link"; echo broken >"$conf/wrong.link"; : >"$conf/warp.conf"
helper port lab share; is 'port share: status' 0 "$rc"; has 'port share' 'lab: the port enp1s0 is shared – SHARE=yes, lab takes it when it starts' "$out"
is 'port share: the other tunnels on this port that are not shared' 'dev mac' "$(sed -n 's/ uses the same port without.*//p' <<<"$out" | xargs)"
helper port lab keep; is 'port keep' '0|lab: the port enp1s0 is for nslanes only – SHARE=no' "$rc|$out"
echo active >"$t/units/systemd-networkd"; mkdir -p "$t/etc/NetworkManager"; helper port lab keep
has 'port keep with NetworkManager' "NetworkManager leaves it alone ($t/etc/NetworkManager/conf.d/90-nslanes.conf)" "$out"; has 'port keep with networkd' 'Unmanaged=yes' "$out"
helper port warp keep; is 'port of a VPN tunnel' '125|nslanes: warp is not a network port (TUNNEL.link)' "$rc|$out"
helper port lab perhaps; has 'port, neither share nor keep' 'usage: nslanes-helper port' "$out"; helper port lab; is 'port without a mode' 125 "$rc"
# while the tunnel has the port, its name and MAC address are in the tunnel's record
rm -r "$t/net/enp1s0" "$t/dev/main/enp1s0"; echo "enp1s0 $mac 1500" >"$run/tmp/mac.port"; helper port mac keep; has 'port in the tunnel' 'mac: the port enp1s0 is for nslanes only' "$out"

# --- the self-test of -4 and -6 ---
fam() { fresh; mkdir -p "$run"; stand_in unshare <<<"$1"; helper selftest; }
fam 'echo ok'; is 'selftest: both work' '-4: ok|-6: ok' "$(paste -sd'|' <<<"$out")"; [[ -s $run/family-selftest ]] || complain 'selftest: a success is not kept'
is 'selftest: the mode of the cache' 644 "$(stat -c %a "$run/family-selftest")"
stand_in unshare <<<'echo broken'; helper selftest; is 'selftest: from the cache' '-4: ok|-6: ok' "$(paste -sd'|' <<<"$out")"
sed -i '1s/.*/older/' "$run/family-selftest"; helper selftest; is 'selftest: after an update' '-4: broken|-6: broken' "$(paste -sd'|' <<<"$out")"
fam '[[ $* == *" selftest 6 "* ]] && echo "no IPv6" || echo ok'; is 'selftest: one works' '-4: ok|-6: no IPv6' "$(paste -sd'|' <<<"$out")"
is 'selftest: a failure is not kept, nothing is left' '' "$(ls -A "$run/tmp")$([[ ! -e $run/family-selftest ]] || echo cache)"
fam 'echo "not permitted" >&2; exit 1'; has 'selftest: no namespace' 'cannot create a test namespace (not permitted)' "$out"
stand_in mktemp <<<'[[ $1 != -d ]] || exit 1; exec /usr/bin/mktemp "$@"'; fam 'echo ok'; has 'selftest: no temporary directory' '-4: no temporary directory' "$out"; rm "$t/bin/mktemp"
stand_in uname <<<'echo riscv64'; fam 'echo ok'; has 'selftest: another machine' '-4: the architecture riscv64 is not supported' "$out"; stand_in uname <<<'echo x86_64'
cp "$t/bin/setpriv" "$t/setpriv"; stand_in setpriv <<<'echo help'; fam 'echo ok'; has 'selftest: an old setpriv' '-4: setpriv has no --seccomp-filter' "$out"; cp "$t/setpriv" "$t/bin/setpriv"
# its inner part, with programs that behave as with and without the filter
inner() {    # inner FAMILY ANSWER-127.0.0.1 ANSWER-::1 WANTED
    here "mount() { :; }; ip() { :; }; setpriv() { case \"\$*\" in *127.0.0.1/1*) echo '$2' ;; *) echo '$3' ;; esac; }; export -f mount ip setpriv
        bash -c \"\$selftest_inner\" selftest $1 /nowhere" >"$t/out" 2>&1; is "selftest, inside: -$1 with '$2', '$3'" "$4" "$(<"$t/out")"
}
no='x: Address family not supported by protocol' yes='x: Connection refused'
inner 4 "$yes" "$no" ok; inner 6 "$no" "$yes" ok
inner 4 "$yes" "$yes" "the seccomp filter did not block IPv6 ($yes)"; inner 6 "$yes" "$yes" "the seccomp filter did not block IPv4 ($yes)"
inner 4 "$no" "$no" "IPv4 does not work under the seccomp filter ($no)"; inner 4 '' "$no" 'IPv4 does not work under the seccomp filter (connected)'

# --- list and names ---
fresh; : >"$conf/warp.conf"; : >"$conf/two.conf"; : >"$conf/two.ovpn"; : >"$conf/Bad.conf"; : >"$conf/name-too-long-1.ovpn"; : >"$conf/warp.auth"; mkdir "$conf/dir.conf"
printf 'DEVICE=x\nDHCP=yes\nSHARE=yes\n' >"$conf/lab.link"
helper list; is 'list' 'lab link share|two conflict|warp wg|! Bad.conf|! name-too-long-1.ovpn' "$(paste -sd'|' <<<"$out")"
helper --version; is 'version' 'nslanes 0.0.0-test api 4' "$out"
helper start two; has 'several configurations' 'has several configurations' "$out"; has 'several configurations: which' '(two.conf two.ovpn)' "$out"
helper start nothere; is 'an unknown tunnel' '125|nslanes: unknown tunnel '"'nothere' (available: lab two warp)" "$rc|$out"
helper start '../warp'; is 'a path as a name' 125 "$rc"; helper start 'warp*'; is 'a pattern as a name' 125 "$rc"
for c in start stop enable disable proxy-on proxy-off; do helper "$c"; is "$c without a tunnel" "125|nslanes: usage: nslanes-helper $c TUNNEL" "$rc|$out"; done
helper; is 'no subcommand' 125 "$rc"; helper nonsense; has 'an unknown subcommand' 'usage: nslanes-helper run|' "$out"
is 'none of this did anything' '' "$(calls)"
fresh; helper start warp; has 'no tunnels at all' 'there are no tunnels yet' "$out"

# --- start, stop, enable, disable ---
u=nslanes@warp.service p=nslanes-proxy@warp
tunnel_is() { is "$1" "$2" "$(cat "$t/units/$u" 2>/dev/null || echo down) $([[ -e $t/enabled/$u ]] && echo enabled || echo -) $([[ -e $run/held/warp ]] && echo held || echo -)"; }
fresh; wg_conf
helper start warp; is 'start' '0|' "$rc|$out"; tunnel_is 'start: held' 'active - held'
helper enable warp; tunnel_is 'enable' 'active enabled held'
rm "$run/held/warp"; helper disable warp; tunnel_is 'disable: it stays up, by hand' 'active - held'
echo 'old reason' >"$run/health/warp.failed" 2>/dev/null; echo 77 >"$t/pids"
helper stop warp; tunnel_is 'stop' 'down - held'    # the mark goes in ExecStopPost
rm -f "$run/held/warp"; helper disable warp; tunnel_is 'disable a tunnel that is down' 'down - -'
[[ ! -e $run/health/warp.failed ]] || complain 'stop: the old reason stays'
fresh; wg_conf; mkdir -p "$run/health"; echo 'reason_dir=1; echo "the server is gone" >"$t/run/nslanes/health/warp.failed"; exit 1' >"$t/start"
helper start warp; is 'a start that fails' '125|nslanes: warp did not start: the server is gone – more: sudo journalctl -u nslanes@warp -n 30' "$rc|$out"
tunnel_is 'a start that fails' 'down - -'
helper enable warp; tunnel_is 'an enable that fails' 'down - -'
fresh; wg_conf; mkdir -p "$run"; : >"$t/busy"; helper start warp; has 'somebody else holds the lock' 'still busy with warp' "$out"; is 'nothing was started' '' "$(calls)"
# without its configuration: it can be stopped and switched off, nothing else
fresh; : >"$conf/other.conf"; echo active >"$t/units/$u"
helper start warp; is 'start without its configuration' 125 "$rc"
for c in stop disable proxy-off; do echo active >"$t/units/$u"; helper "$c" warp; is "$c without its configuration" '0|' "$rc|$out"; done
rm -f "$t/units/$u" "$run/held/warp"; : >"$t/enabled/$u"; helper disable warp; tunnel_is 'disable without its configuration' 'down - -'

# --- the proxy ---
sed -i "s|/usr/lib/systemd/systemd-socket-proxyd|$t/bin/socket-proxyd|" "$t/bin/nslanes-helper"; stand_in socket-proxyd <<<"$log"
dropin() { echo "$t/etc/systemd/system/nslanes-proxy@$1.socket.d/port.conf"; }
fresh; wg_conf; mkdir -p "$(dirname "$(dropin x)")"; printf '[Socket]\nListenStream=127.0.0.1:1081\n' >"$(dropin x)"; echo 'sport = :1082' >"$t/listening"
helper proxy-on warp; is 'proxy-on' '0|' "$rc|$out"
is 'proxy-on: a port no tunnel and nobody else has' 'ListenStream=127.0.0.1:1083' "$(tail -n 1 "$(dropin warp)")"
[[ -e $t/enabled/$p.socket && $(calls) == *daemon-reload*enable* ]] || complain "proxy-on: $(calls)"
: >"$t/calls"; echo 'sport = :1083' >"$t/listening"; helper proxy-on warp
is 'proxy-on again: the port stays' 'ListenStream=127.0.0.1:1083' "$(tail -n 1 "$(dropin warp)")"; hasnt 'proxy-on again' daemon-reload "$(calls)"
helper start warp; helper stop warp
[[ -e $run/paused/warp && -e $t/units/$p.socket ]] || complain 'stop: the proxy must pause and keep its port'
helper start warp; [[ ! -e $run/paused/warp ]] || complain 'start: the proxy is still paused'
helper proxy-off warp; [[ ! -e $t/enabled/$p.socket && ! -e $t/units/$p.socket && -e $(dropin warp) ]] || complain 'proxy-off: still on, or it forgot its port'
# somebody has bound a port without listening on it: ss does not show it, systemd does not get it
real_ctl=$(<"$t/bin/systemctl"); sed -i '3i [[ "$*" != "start nslanes-proxy@"*.socket ]] || ! grep -qE "=127.0.0.1:(1082|1083)$" "$t/etc/systemd/system/$u.d/port.conf" || { echo "Job failed" >\&2; exit 1; }' "$t/bin/systemctl"
sed -i "3i u=\${*: -1}" "$t/bin/systemctl"
helper proxy-on warp; is 'proxy-on: the port programs know is taken' '125|ListenStream=127.0.0.1:1083' "$rc|$(tail -n 1 "$(dropin warp)")"
rm "$(dropin warp)" "$t/enabled/$p.socket"; rm -f "$t/listening"; helper proxy-on warp
is 'proxy-on: the next port that works' '0||ListenStream=127.0.0.1:1084' "$rc|$out|$(tail -n 1 "$(dropin warp)")"
sed -i 's/(1082|1083)/[0-9]*/' "$t/bin/systemctl"; rm "$(dropin warp)"; helper proxy-on warp
is 'proxy-on: no port works: status' 125 "$rc"; has 'proxy-on: no port works' 'did not start on any of 20 ports' "$out"
[[ ! -e $(dropin warp) && ! -e $t/enabled/$p.socket ]] || complain 'proxy-on: no port works, but one is left'
printf '%s\n' "$real_ctl" >"$t/bin/systemctl"; mkdir -p "$(dirname "$(dropin warp)")"; : >"$(dropin warp)"
echo 'PROXY_PORT_BASE=65417' >"$t/etc/nslanes/nslanes.conf"; rm "$(dropin warp)"
for (( i = 65417; i < 65535; i++ )); do mkdir -p "$(dirname "$(dropin "p$i")")"; echo "ListenStream=127.0.0.1:$i" >"$(dropin "p$i")"; done
helper proxy-on warp; is 'the last port' 'ListenStream=127.0.0.1:65535' "$(tail -n 1 "$(dropin warp)")"
rm "$(dropin warp)"; echo 'sport = :65535' >"$t/listening"; helper proxy-on warp; is 'no free port: status' 125 "$rc"; has 'no free port' 'between 65417 and 65535' "$out"
[[ ! -e $(dropin warp) ]] || complain 'no free port, but one was written'
# its service when it cannot be used: only closes connections, as nobody, and does not touch the tunnel
serve() {    # serve NAME WANTED
    echo "$slice/system-nslanes\\x2dproxy.slice/nslanes-proxy@warp.service" >"$t/cgroup"; as_unit mainpid proxy warp
    has "proxy, $1" "$2" "$out"; has "proxy, $1: closes connections" 'socket-proxyd --exit-idle-time=10s '"$run/no-tunnel.sock" "$(calls)"
    has "proxy, $1: as nobody" 'setpriv --reuid=65534 --regid=65534 --clear-groups --no-new-privs' "$(calls)"; hasnt "proxy, $1: starts nothing" 'systemctl start' "$(calls)"
}
fresh; wg_conf; mkdir -p "$run/paused"; : >"$run/paused/warp"; serve paused 'the proxy is paused'
rm "$run/paused/warp"; echo 'EXCLUSIVE=X' >"$t/etc/nslanes/nslanes.conf"; serve 'broken settings' 'the settings have an error'
rm "$t/etc/nslanes/nslanes.conf" "$conf/warp.conf"; serve 'no configuration' 'has no configuration any more'
wg_conf; cp "$t/bin/nslanes-helper" "$t/helper"; sed -i 's/command -v microsocks/command -v microsocks-is-not-here/' "$t/bin/nslanes-helper"
serve 'no microsocks' 'microsocks is not installed'; cp "$t/helper" "$t/bin/nslanes-helper"
# when it can be used: in the tunnel, and only when the listener on 1080 is microsocks itself, by its user
stand_in nsenter <<<'echo "nsenter $1" >>"$t/calls"; while [[ $1 == --net=* || $1 == -- ]]; do shift; done; [[ $1 != sh ]] || exit 0; exec "$@"'
stand_in microsocks <<<'[[ $1 != -h ]] || { cat "$t/microsocks-help" 2>/dev/null; exit; }; echo "microsocks $* fd3=$([[ -e /proc/self/fd/3 ]] && echo open || echo closed)" >>"$t/calls"; exec /usr/bin/sleep 20 >/dev/null 2>&1'
real_ss=$(<"$t/bin/ss")
proxied() {    # proxied LISTENER – sets out
    fresh; wg_conf; echo active >"$t/units/$u"; mkdir -p "$t/dev/warp" "$t/etc/netns/warp" "$run"
    cp "$t/etc/nsswitch.conf" "$t/etc/netns/warp/nsswitch.conf"; printf '%s\n' "$1" >"$t/listener"; stand_in ss <<<'cat "$t/listener"'
    echo "$slice/system-nslanes\\x2dproxy.slice/nslanes-proxy@warp.service" >"$t/cgroup"; as_unit mainpid proxy warp 3</dev/null
    pkill -P "$(<"$t/mainpid")" -x sleep; :
}
proxied 'LISTEN 0 128 127.0.0.1:1080 0.0.0.0:* uid:65534 ino:1 sk:1 cgroup:/x'
is 'the proxy: status' '0|' "$rc|$out"
has 'the proxy: hands over inside the tunnel' "nsenter --net=$t/run/netns/warp$nl" "$(calls)"
has 'the proxy: as nobody' "setpriv --reuid=65534 --regid=65534 --clear-groups --no-new-privs  $t/bin/socket-proxyd --exit-idle-time=5min 127.0.0.1:1080" "$(calls)"
has 'the proxy: microsocks without the socket' 'microsocks -i 127.0.0.1 -p 1080 fd3=closed' "$(calls)"
echo ' -q quiet ' >"$t/microsocks-help"; proxied 'LISTEN 0 128 127.0.0.1:1080 0.0.0.0:* uid:65534 ino:1'; has 'the proxy: a newer microsocks logs nothing' 'microsocks -q -i 127.0.0.1' "$(calls)"
proxied 'LISTEN 0 128 127.0.0.1:1080 0.0.0.0:* users:(("microsocks")) uid:1000 ino:1 cgroup:/x uid:65534 '
has 'the proxy: a program of somebody else has the port' 'did not start listening in warp' "$out"; has 'the proxy: … connections are closed' "$run/no-tunnel.sock" "$(calls)"
hasnt 'the proxy: … and not handed over' 5min "$(calls)"; is 'the proxy: … its marker is gone' '' "$(ls "$run/runs")"
: >"$t/nft-refuses"; { fresh; } 2>/dev/null; wg_conf; echo active >"$t/units/$u"; mkdir -p "$t/dev/warp" "$run"; : >"$t/nft-refuses"; serve 'no nftables rules' 'nftables rules could not be loaded'
printf '%s\n' "$real_ss" >"$t/bin/ss"
# the tunnel has ended by itself: a proxy that runs in it goes too (here every main process is outside of PID 1's network)
fresh; wg_conf; unit_down() { echo "$slice/system-nslanes.slice/nslanes@warp.service" >"$t/cgroup"; as_unit mainpid down warp; }
unit_down; [[ -n $(readlink /proc/1/ns/net) ]] || has 'down: the proxy inside goes too' "systemctl stop --no-block $p.service" "$(calls)"

# --- run -----------------------------------------------------------------------------------------------------
running() {    # running – the tunnel is up
    fresh; wg_conf; echo active >"$t/units/$u"; mkdir -p "$t/dev/warp" "$t/etc/netns/warp" "$run"; echo '1: x inet' >"$t/addresses"
    printf '# nslanes\nnameserver 1.1.1.1\nnameserver fd00::53\nsearch a\n' >"$t/etc/netns/warp/resolv.conf"
    cp "$t/etc/nsswitch.conf" "$t/etc/netns/warp/nsswitch.conf"
}
running; helper run warp sh -c 'echo "$NETNS <$1> <$2>"; exit 42' sh 'a  b' ''
is 'run: in the tunnel, arguments and status as they are' '42|warp <a  b> <>' "$rc|$out"
has 'run: as the calling user' 'setpriv --reuid=1000 --regid=1000 --init-groups --reset-env' "$(calls)"
has 'run: nscd hidden' "nslanes $t/run/nscd" "$(calls)"
is 'run: no marker is left' '' "$(ls "$run/runs")"
has 'run: an on-demand tunnel gets its watcher' "systemd-run --quiet --collect --unit=nslanes-reap-warp $t/bin/nslanes-helper reap warp" "$(calls)"
running; helper run warp sh -c 'ls "$0"' "$run/runs"; has 'run: a marker while it runs' warp. "$out"
running; rm "$t/units/$u"; helper run warp true; has 'run: starts the tunnel' "systemctl start $u" "$(calls)"
running; mkdir -p "$run/held"; : >"$run/held/warp"; helper run warp true; hasnt 'run: held, no watcher' systemd-run "$(calls)"
running; helper run warp sh -c 'kill -TERM $$'; is 'run: ended by a signal, without a word from bash' '143|' "$rc|$out"
for v in 'SUDO_UID=0 SUDO_GID=0' 'SUDO_UID= SUDO_GID=' 'SUDO_UID=1000 SUDO_GID=x' 'SUDO_UID=01000 SUDO_GID=1'; do
    read -ra vars <<<"$v"; running; helper run warp true; is "run: $v" '125|' "$rc|$(calls)"
done
vars=(SUDO_UID=1000 SUDO_GID=1000)
helper run warp; has 'run without a command' 'usage: nslanes-helper run' "$out"
running; rm "$t/etc/netns/warp/nsswitch.conf"; helper run warp sh -c 'echo ran'; is 'run: not without the nsswitch.conf of the tunnel' '125|nslanes: warp is not ready (nsswitch.conf) – try again, or stop and start it' "$rc|$out"
running; mkdir -p "$run/runs/.used.warp"; helper run warp true; is 'run: a watcher even when the time cannot be written' 1 "$(calls | grep -c -m 1 '^systemd-run')"
running; mkdir -p "$run/runs" "$run/tmp"; : >"$run/runs/warp.99999999"; : >"$run/tmp/warp.99999999.bpf"; inside has_runs warp; is 'the filter of a killed run goes with its marker' '' "$(ls "$run/runs" "$run/tmp" | grep 9999)"
running; mkdir -p "$run/tmp" "$run/owned"; : >"$run/owned/warp"; : >"$run/tmp/warp.99999999.resolv"; inside tunnel_down warp; is 'its resolv.conf goes with the tunnel' '' "$(ls "$run/tmp")"
# -4, -6
works() { printf '%s\n4 ok\n6 %s\n' "0.0.0-test x86_64 2.42" "$1" >"$run/family-selftest"; }
running; works ok; helper run -4 warp sh -c 'ls "$0"' "$run/tmp"; is 'run -4: status' 0 "$rc"
has 'run -4: the filter' "--no-new-privs --seccomp-filter $run/tmp/warp." "$(calls)"; has 'run -4: its files are there' .bpf "$out"
running; works ok; helper run -4 warp sh -c 'cat "$0"/warp.*.resolv' "$run/tmp"; is 'run -4: only its servers' '# nslanes|nameserver 1.1.1.1|search a' "$(paste -sd'|' <<<"$out")"
running; works ok; helper run -6 warp sh -c 'cat "$0"/warp.*.resolv' "$run/tmp"; is 'run -6: only its servers' '# nslanes|nameserver fd00::53|search a' "$(paste -sd'|' <<<"$out")"
[[ -z $(ls "$run/tmp" | grep bpf) ]] || complain 'run -6: the filter stays behind'
running; works ok; sed -i /fd00/d "$t/etc/netns/warp/resolv.conf"; helper run -6 warp true; has 'run -6 without such a server' 'has no IPv6 DNS server' "$out"; is 'run -6 without such a server: nothing is left' '' "$(ls "$run/tmp" "$run/runs" | grep -v :)"
running; works ok; : >"$t/addresses"; helper run -6 warp true; is 'run -6 without an address' '125|nslanes: tunnel warp has no IPv6 address' "$rc|$out"
running; works 'the kernel has no IPv6'; helper run -6 warp true; is 'run -6 where it does not work' '125|nslanes: -4/-6 are not available on this system: the kernel has no IPv6' "$rc|$out"

# --- Ctrl+Z: ignored while the lock is held (others would wait for a stopped process), and only then ---
fresh; wg_conf
ignored() { local m; while read -r _ m; do (( 16#$m >> 19 & 1 )) && echo ignored || echo not; done; }
is 'Ctrl+Z with and without the lock' 'ignored not' "$(here 'lock warp; grep SigIgn /proc/self/status; unlock; grep SigIgn /proc/self/status' | ignored | xargs)"
running; helper run warp grep SigIgn /proc/self/status; is 'Ctrl+Z works for the program' not "$(ignored <<<"$out")"

# --- a caller that does not read what the helper says (a full pipe, Ctrl+S): nobody else waits for the lock meanwhile ---
mkfifo "$t/pipe"; exec {pipe}<>"$t/pipe"
unread() {    # unread NAME SUBCOMMAND… – the helper has something to say and cannot; are its locks free?
    local i=0 n pid f held='' was='' now
    timeout 0.1 head -c 1M /dev/zero >&"$pipe"
    "$t/bin/nslanes-helper" "${@:2}" >/dev/null 2>"$t/pipe" {pipe}>&- & pid=$!
    # it waits: the same processes for half a second, all asleep (not every kernel says in wchan for what)
    for (( n = 0; i < 10 && n < 200; n++ )); do
        now=$(for f in "$pid" $(pgrep -P "$pid"); do sed 's/^\([0-9]*\) .*) \(.\) .*/\1\2/' "/proc/$f/stat"; done 2>/dev/null | xargs)
        if [[ -n $now && $now == "$was" && $now != *[!0-9S\ ]* ]]; then i=$(( i + 1 )); else i=0; fi
        was=$now; /usr/bin/sleep 0.05
    done
    (( i == 10 )) || complain "not read, $1: it did not wait"
    # a second for a systemctl it was interrupted in
    for f in "$run"/runs/.lock*; do /usr/bin/flock -w 1 "$f" true || held+=" ${f##*/}"; done
    is "not read, $1: locks held" '' "$held"
    [[ -n $(timeout 0.3 cat <&"$pipe" | tr -d '\0') ]] || complain "not read, $1: it had nothing to say"
    { pkill -KILL -P "$pid"; kill -KILL "$pid"; wait "$pid"; } 2>/dev/null    # TERM may be ignored
}
in_tunnel() { fresh; wg_conf; echo active >"$t/units/$u"; mkdir -p "$t/dev/warp" "$run"; echo "$$" >"$t/pids"; }
in_tunnel; helper stop warp; is 'stop: programs still run' '0|nslanes: programs that still run in warp (of another user?) have no network now' "$rc|$out"
in_tunnel; unread 'stop, programs still run' stop warp
fresh; wg_conf; echo 'exit 1' >"$t/start"; unread 'a start that fails' start warp
fresh; wg_conf; for n in grp-a grp-b; do cp "$conf/warp.conf" "$conf/$n.conf"; done
echo 'EXCLUSIVE=grp' >"$t/etc/nslanes/nslanes.conf"; echo active >"$t/units/nslanes@grp-a.service"
helper start grp-b; is 'the other one of the group: said once' '0|nslanes: grp-a went down: only one grp-* tunnel can run at a time' "$rc|$out"
echo active >"$t/units/nslanes@grp-a.service"; rm "$t/units/nslanes@grp-b.service"; unread 'the other one of the group goes down' start grp-b
for f in '' "$t/enabled/nslanes@grp-b.service"; do    # on demand and permanent
    echo active >"$t/units/nslanes@grp-a.service"; rm -f "$t/units/nslanes@grp-b.service"; [[ -z $f ]] || : >"$f"
    echo 'kill -TERM "$PPID"; /usr/bin/sleep 0.1; exit 1' >"$t/start"; helper start grp-b; rm "$t/start"
    is "interrupted${f:+, permanent}: what was done is said" '143|nslanes: grp-a went down: only one grp-* tunnel can run at a time' "$rc|$out"
done
fresh; wg_conf; echo 'PROXY_PORT_BASE=65417' >"$t/etc/nslanes/nslanes.conf"
for (( i = 65417; i < 65536; i++ )); do mkdir -p "$(dirname "$(dropin "p$i")")"; echo "ListenStream=127.0.0.1:$i" >"$(dropin "p$i")"; done
unread 'no free port for the proxy' proxy-on warp
real_ctl=$(<"$t/bin/systemctl"); sed -i '2a [[ $1 != stop ]] || echo "Warning: the unit file changed on disk" >\&2' "$t/bin/systemctl"
fresh; wg_conf; echo active >"$t/units/$u"; helper stop warp; is 'what systemctl says is passed on' '0|Warning: the unit file changed on disk' "$rc|$out"
echo active >"$t/units/$u"; unread 'systemctl has something to say' stop warp
# also what it says while a start is taken back, and the errors of any other program
fresh; wg_conf; echo 'kill -TERM "$PPID"; /usr/bin/sleep 0.1; exit 1' >"$t/start"; unread 'interrupted, systemctl has something to say' start warp
printf '%s\n' "$real_ctl" >"$t/bin/systemctl"
fresh; wg_conf; rmdir "$t/etc/systemd/system"; : >"$t/etc/systemd/system"
helper proxy-on warp; is 'a file that cannot be written: status' 1 "$rc"; has 'a file that cannot be written' 'mkdir: ' "$out"
unread 'a file that cannot be written' proxy-on warp; rm "$t/etc/systemd/system"; exec {pipe}>&-
# a stop that is interrupted has said what it did
in_tunnel; real_ctl=$(<"$t/bin/systemctl"); sed -i '2a [[ "$1 $2" != "stop $u" ]] || { kill -TERM "$PPID"; /usr/bin/sleep 0.1; }' "$t/bin/systemctl"; sed -i "2a u=$u" "$t/bin/systemctl"
helper stop warp; is 'stop, interrupted' '143|nslanes: programs that still run in warp (of another user?) have no network now' "$rc|$out"
printf '%s\n' "$real_ctl" >"$t/bin/systemctl"
# standard error that cannot be written: the program runs all the same
group() { fresh; wg_conf; for n in grp-a grp-b; do cp "$conf/warp.conf" "$conf/$n.conf"; done; echo 'EXCLUSIVE=grp' >"$t/etc/nslanes/nslanes.conf"; echo active >"$t/units/nslanes@grp-a.service"; mkdir -p "$t/dev/grp-b" "$t/etc/netns/grp-b" "$run"; cp "$t/etc/nsswitch.conf" "$t/etc/netns/grp-b/"; }
group; is 'standard error is full' '0 ran' "$(env "${vars[@]}" "$t/bin/nslanes-helper" run grp-b sh -c 'echo ran >"$0"' "$t/ran" 2>/dev/full; echo "$? $(cat "$t/ran")")"
is 'nothing is left of the messages' '' "$(ls -A "$run/runs" | grep -v '^\.lock\|^\.used')"

(( bad )) || echo "tunnels ok"
exit "$bad"
