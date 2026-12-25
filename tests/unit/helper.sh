#!/bin/bash
# SPDX-License-Identifier: MIT
# helper.sh – single functions of nslanes-helper without root, systemd or tunnels: what is read from the settings and
# configurations, what is written for the resolver, NetworkManager and nslanes, and when tunnels are started and stopped.
# What would change the system is replaced below and only written down.
# shellcheck disable=SC2030,SC2031,SC2034,SC2154,SC2317,SC2329    # variables and functions of the helper, which is read below
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
t=$(mktemp -d) && trap 'rm -rf "${t:?}"' EXIT
# shellcheck source=/dev/null
for part in src/helper/[0-8]*.sh; do . "$part"; done
set +e
umask 022

conf_dir=$t/conf settings_file=$t/nslanes.conf run_dir=$t/run
runs_dir=$t/run/runs tmp_dir=$t/run/tmp held_dir=$t/run/held health_dir=$t/run/health owned_dir=$t/run/owned
nm_conf=$t/nm/conf.d/90-nslanes.conf
mkdir -p "$conf_dir" "$runs_dir" "$tmp_dir" "$held_dir" "$health_dir" "$owned_dir" "$t/netns" "$t/net"
# functions with paths of the system in them get those of the test
for f in resolv_write port_plan port_apply ports_with_mac; do
    eval "$(declare -f "$f" | sed "s|/etc/netns/|$t/netns/|g; s|/etc/NetworkManager|$t/nm|g; s|/sys/class/net/|$t/net/|g")"
done
prepare_run_dir() { :; }
chgrp() { :; }              # there may be no group nslanes here
env() { shift 2; "$@"; }    # only env -u NOTIFY_SOCKET systemctl …: the one below
timeout() { shift; "$@"; }
empty() { rm -rf "${1:?}"; mkdir -p "$1"; }

bad=0 nl=$'\n'
complain() { echo "helper.sh: $*" >&2; bad=1; }
is() { [[ $3 == "$2" ]] || complain "$1: expected '$2', got '$3'"; }                # is NAME WANTED GOT
has() { [[ $3 == *"$2"* ]] || complain "$1: expected something with '$2', got '$3'"; }
# in_sub COMMAND… – with set -e as in the helper; sets rc and out (what it printed, also as errors)
in_sub() { out=$(set -e; "$@" 2>&1); rc=$?; }

# --- settings and groups ---
settings() {    # settings NAME TEXT WANTED – "GROUPS|PORT", or !MESSAGE when it is refused
    printf '%s' "$2" >"$settings_file"
    show() { read_settings; echo "${exclusive[*]}|$port_base"; }
    in_sub show
    if [[ $3 == '!'* ]]; then is "$1: status" 125 "$rc"; has "$1" "${3#!}" "$out"; else is "$1" "$3" "$out"; fi
}
settings 'no settings'          ''                                        '|1081'
settings 'both'                 "EXCLUSIVE=proton nord${nl}PROXY_PORT_BASE=2000$nl" 'proton nord|2000'
settings 'spaces and comments'  "  EXCLUSIVE = proton   # one${nl}# PROXY_PORT_BASE=5$nl" 'proton|1081'
settings 'quotes'               "EXCLUSIVE=\"proton nord\"${nl}PROXY_PORT_BASE='3000'" 'proton nord|3000'
settings 'no newline at the end' 'PROXY_PORT_BASE=1500'                   '|1500'
settings 'zeros in front'       'PROXY_PORT_BASE=01500'                   '|1500'
settings 'unknown keys'         "FOO=bar${nl}exclusive=x${nl}nonsense$nl" '|1081'
settings 'never run'            "EXCLUSIVE=\$(touch$nl"                   '!invalid prefix'
settings 'an empty list'        'EXCLUSIVE='                              '|1081'
settings 'the last port base'   'PROXY_PORT_BASE=65417'                   '|65417'
settings 'port base too high'   'PROXY_PORT_BASE=65418'                   '!between 1 and 65417'
settings 'port base zero'       'PROXY_PORT_BASE=0'                       '!between 1 and 65417'
settings 'port base no number'  'PROXY_PORT_BASE=x'                       '!between 1 and 65417'
settings 'one group in another' 'EXCLUSIVE=proton proton-free'            '!EXCLUSIVE has proton and a longer prefix'
settings_file=$t/none in_sub show; is 'without the file' '|1081' "$out"

exclusive=(proton nord)
while read -r name want; do is "group_of $name" "${want#-}" "$(group_of "$name")"; done <<'LIST'
proton-nl  proton
nord-1-2   nord
proton     -
protonx-nl -
my-proton  -
LIST
exclusive=()
is 'group_of without groups' '' "$(group_of proton-nl)"

# --- network ports: the configuration ---
link() {    # link NAME TEXT WANTED – "DEVICE|MAC|DHCP|SHARE|ADDRESSES|GATEWAYS|DNS", or !MESSAGE
    printf '%s' "$2" >"$conf_dir/x.link"
    show() { link_read x; echo "$link_dev|$link_mac|$link_dhcp|$link_share|${link_addrs[*]}|${link_gws[*]}|${link_dns[*]}"; }
    in_sub show
    if [[ $3 == '!'* ]]; then is "$1: status" 125 "$rc"; has "$1" "${3#!}" "$out"; else is "$1" "$3" "$out"; fi
}
dev=DEVICE=enp1s0$nl a4=ADDRESS=192.168.1.100/24$nl
link 'static'           "$dev${a4}GATEWAY=192.168.1.1${nl}DNS=1.1.1.1"      'enp1s0||||192.168.1.100/24|192.168.1.1|1.1.1.1'
link 'DHCP'             "MAC=AA:bb:CC:dd:EE:ff${nl}DHCP=yes${nl}SHARE=on"   '|aa:bb:cc:dd:ee:ff|1|1|||'
link 'both families'    "${dev}ADDRESS=10.0.0.2/8, fd00::2/64${nl}GATEWAY=10.0.0.1 fd00::1" 'enp1s0||||10.0.0.2/8 fd00::2/64|10.0.0.1 fd00::1|'
link 'spaces, comments' "# port${nl}  DEVICE = enp1s0  # desk$nl$nl$a4"    'enp1s0||||192.168.1.100/24||'
link 'the last SHARE counts' "$dev${a4}SHARE=yes${nl}SHARE=no"             'enp1s0||||192.168.1.100/24||'
link 'no port'          "$a4"                                              '!DEVICE= or MAC= is missing'
link 'two names'        "$dev${a4}MAC=aa:bb:cc:dd:ee:ff"                   '!DEVICE= and MAC= together'
link 'two devices'      "DEVICE=a b$nl$a4"                                 '!DEVICE takes the name of one'
link 'a path as device' "DEVICE=../x$nl$a4"                                '!DEVICE takes the name of one'
link 'not a MAC'        "MAC=aa:bb:cc:dd:ee$nl$a4"                         '!MAC takes one MAC address'
link 'no address'       "$dev"                                             '!ADDRESS= or DHCP=yes is missing'
link 'no prefix length' "${dev}ADDRESS=192.168.1.100"                      '!prefix length'
link 'DHCP and ADDRESS' "$dev${a4}DHCP=yes"                                '!together'
link 'two gateways'     "$dev${a4}GATEWAY=192.168.1.1 192.168.1.2"         '!one IPv4 gateway at most'
link 'a name as DNS'    "$dev${a4}DNS=dns.example"                         '!DNS takes addresses'
link 'neither yes nor no' "$dev${a4}SHARE=perhaps"                         '!SHARE is yes or no'
link 'an unknown key'   "$dev${a4}VLAN=5"                                  '!unknown key VLAN'
link 'not a key'        "$dev${a4}hello"                                   '!line 3: not KEY=value'

for w in '' '10 (unmanaged)' 10; do nm_leaves "$w" || complain "nm_leaves: '$w' is managed"; done
for w in '100 (connected)' '20 (unavailable)' '30 (disconnected)' '110 (deactivating)'; do ! nm_leaves "$w" || complain "nm_leaves: '$w' is not managed"; done

for w in yes:1 TRUE:1 on:1 1:1 no: False: off: 0:; do yes_no "${w%%:*}" || complain "yes_no ${w%%:*} is refused"; is "yes_no $w" "${w#*:}" "$yes"; done
for w in '' y maybe 2; do ! yes_no "$w" || complain "yes_no takes '$w'"; is "yes_no '$w'" '' "$yes"; done

shared() { printf '%s' "$1" >"$conf_dir/x.link"; link_shared x; }
shared "$dev${a4}SHARE=yes" || complain 'link_shared: SHARE=yes is not shared'
! shared "$dev$a4" || complain 'link_shared: shared without SHARE='
! shared "$dev${a4}SHARE=yes${nl}broken" || complain 'link_shared: a broken file is shared'

# --- network ports: SHARE= and NetworkManager's list ---
mac1=aa:00:00:00:00:01 mac2=aa:00:00:00:00:02
for d in "enp1s0 $mac1" "usb0 $mac2"; do mkdir -p "$t/net/${d% *}/device"; echo "${d#* }" >"$t/net/${d% *}/address"; done
link_mac_of() { ! [[ -e $t/net/$1 ]] || cat "$t/net/$1/address"; }
nm=1 nm_reload=0
nm_running() { [[ -n $nm ]]; }
nm_state() { if [[ $(<"$t/calls") == *disconnect* ]]; then echo '10 (unmanaged)'; else echo '100 (connected)'; fi; }
nmcli() { echo "nmcli $*" >>"$t/calls"; [[ $1 != general ]] || return "$nm_reload"; }
ports() {    # ports LINE – two tunnels, and the line in NetworkManager's file (nothing: there is no file)
    empty "$conf_dir"; empty "$t/nm/conf.d"; : >"$t/calls"
    printf 'DEVICE=enp1s0\nADDRESS=10.0.0.2/24' >"$conf_dir/lab.link"
    printf 'MAC=%s\nSHARE=no   # mine\nDHCP=yes\nSHARE=yes\n' "$mac2" >"$conf_dir/usb.link"
    [[ -z $1 ]] || printf '%s\n' '# comment' '[keyfile]' "$1" >"$nm_conf"
}
port() { apply() { port_plan "$1" "$2"; port_apply "$1" "$2"; }; in_sub apply "$1" "$2"; }
nm_list() { [[ ! -e $nm_conf ]] || sed -n 's/^unmanaged-devices+=//p' "$nm_conf"; }
port_case() {    # port_case TUNNEL MODE BEFORE AFTER – the list
    ports "${3:+unmanaged-devices$3}"
    port "$1" "$2"
    is "port $1 $2 (before: $3): status" 0 "$rc$out"
    is "port $1 $2 (before: $3)" "$4" "$(nm_list)"
}
ports ''; printf '[keyfile]\nunmanaged-devices+=interface-name:tap0' >"$nm_conf"; port lab keep
is 'port: the last line without a newline' 'interface-name:tap0;interface-name:enp1s0' "$(nm_list)"
port_case lab keep  ''                                           'interface-name:enp1s0'
port_case lab keep  "+=mac:$mac2"                                "mac:$mac2;interface-name:enp1s0"
port_case lab keep  '+=interface-name:enp1s0'                    'interface-name:enp1s0'
port_case lab keep  "=INTERFACE-NAME:enp1s0, interface-name:tap0 ;" 'interface-name:tap0;interface-name:enp1s0'
port_case lab keep  "+=mac:$mac1"                                "mac:$mac1;interface-name:enp1s0"
port_case usb keep  ''                                           "mac:$mac2"
port_case lab share "+=mac:$mac2;interface-name:enp1s0"          "mac:$mac2"
port_case lab share "+=mac:$mac1;interface-name:enp1s0;mac:$mac2" "mac:$mac2"
port_case usb share "+=interface-name:usb0"                      ''
[[ ! -e $nm_conf ]] || complain 'port share: an empty list stays behind'

ports ''; port lab keep
is 'port keep writes SHARE=no' "DEVICE=enp1s0${nl}ADDRESS=10.0.0.2/24${nl}SHARE=no" "$(<"$conf_dir/lab.link")"
is 'port: the modes of the files' '600 644' "$(stat -c %a "$conf_dir/lab.link" "$nm_conf" | xargs)"
is 'port keep: what NetworkManager is told' 'nmcli device disconnect enp1s0 nmcli general reload conf' "$(xargs <"$t/calls")"
eval "real_$(declare -f nm_state)"
for w in '10 (unmanaged)' '20 (unavailable)' '30 (disconnected)'; do
    nm_state() { if [[ $(<"$t/calls") == *reload* ]]; then echo 10; else echo "$w"; fi; }
    ports ''; port lab keep; is "port keep, $w: nothing to disconnect" 'nmcli general reload conf' "$(<"$t/calls")"
done
# NetworkManager takes a moment to let go: the command waits for it
nm_state() {
    [[ $(<"$t/calls") == *reload* ]] || { echo '100 (connected)'; return; }
    echo look >>"$t/looks"
    if (( $(wc -l <"$t/looks") > 3 )); then echo '10 (unmanaged)'; else echo '100 (connected)'; fi
}
: >"$t/looks"; ports ''; port lab keep; is 'port keep waits until NetworkManager has let go' 4 "$(wc -l <"$t/looks")"
eval "$(declare -f real_nm_state | sed '1s/real_//')"
ports ''; port usb share
is 'port share: one SHARE= stays, with its comment' "MAC=$mac2${nl}SHARE=yes    # mine${nl}DHCP=yes" "$(<"$conf_dir/usb.link")"
ports ''; before=$(<"$conf_dir/lab.link"); printf '[keyfile]\n[device]\nx=1\n' >"$nm_conf"; port lab keep
is 'port: a file with more in it: status' 125 "$rc"; has 'port: a file with more in it' 'line 2: more than the list' "$out"
is 'port: … changes nothing' "$before" "$(<"$conf_dir/lab.link")"
nm_reload=1; ports ''; port lab keep; nm_reload=0
is 'port: NetworkManager does not reload: status' 125 "$rc"; has 'port: NetworkManager does not reload' 'did not reload' "$out"
ports ''; rm -r "${t:?}/nm"; port lab keep
is 'port without NetworkManager' '0|SHARE=no' "$rc|$(tail -n 1 "$conf_dir/lab.link")"; [[ ! -e $t/nm ]] || complain 'port: made a directory for NetworkManager'

# --- the resolver's file ---
resolv() {    # resolv NAME STATUS SERVERS DOMAINS WANTED – the lines after the header, with | between them
    in_sub resolv_write x 'DNS from a test' "$3" "$4"
    is "resolv.conf: $1: status" "$2" "$rc$out"
    is "resolv.conf: $1" "# nslanes: DNS from a test${5:+|$5}" "$(paste -sd'|' "$t/netns/x/resolv.conf")"
}
mkdir "$t/netns/x"
resolv 'plain'              0 '1.1.1.1 2606:4700::1111' 'a.example b.example' 'nameserver 1.1.1.1|nameserver 2606:4700::1111|search a.example b.example'
resolv 'each once'          0 '1.1.1.1 1.1.1.1 9.9.9.9' 'a a'      'nameserver 1.1.1.1|nameserver 9.9.9.9|search a'
resolv 'three at most'      0 '1.1.1.1 1.1.1.2 1.1.1.3 1.1.1.4' '' 'nameserver 1.1.1.1|nameserver 1.1.1.2|nameserver 1.1.1.3'
resolv 'none'               1 '' 'a.example'                       'search a.example'
resolv 'nothing malformed'  1 'dns.example 1.1.1 fe80::1%eth0 ;' '-x a/b a;b .' ''
resolv 'newlines'           0 "1.1.1.1${nl}options x" ''           'nameserver 1.1.1.1'
inode=$(stat -c %i "$t/netns/x/resolv.conf"); resolv 'again' 0 '9.9.9.9' '' 'nameserver 9.9.9.9'
is 'resolv.conf stays the same file (it is bind-mounted)' "$inode" "$(stat -c %i "$t/netns/x/resolv.conf")"
in_sub resolv_write no-such-tunnel h 1.1.1.1; is 'resolv.conf cannot be written' 125 "$rc"

# --- WireGuard configurations ---
cat >"$conf_dir/wg.conf" <<'CONF'
Address = 9.9.9.9/32
[Interface]
PrivateKey = SECRET=
Address = 10.0.0.2/32,fd00::2/128   # both
 address=10.0.0.3/32
DNS = 1.1.1.1, example.org
#MTU = 1
[Peer]
PublicKey = KEY1=
AllowedIPs = 0.0.0.0/0
Endpoint = vpn.example:51820   # first
[peer]
publickey=KEY2=
PresharedKey = SECRET2=
ENDPOINT=[2001:db8::1]:51820
PersistentKeepalive = 025
[Peer]
PublicKey = NOENDPOINT=
PersistentKeepalive = 5
[Peer]
Endpoint = nokey:1
[Peer]
PublicKey = KEY3=
Endpoint = 192.0.2.1:1
PersistentKeepalive = off
CONF
is 'addresses' '10.0.0.2/32 fd00::2/128 10.0.0.3/32' "$(interface_values address "$conf_dir/wg.conf" | xargs)"
is 'dns'       '1.1.1.1 example.org'                 "$(interface_values dns "$conf_dir/wg.conf" | xargs)"
is 'no mtu'    ''                                     "$(interface_values mtu "$conf_dir/wg.conf")"
wg-quick() { cat "$2"; }
wg_peers "$conf_dir/wg.conf"
got=''; for k in "${p_keys[@]}"; do got+="$k ${p_conf[$k]} ${p_keep[$k]}, "; done
is 'peers' 'KEY1= vpn.example:51820 0, KEY2= [2001:db8::1]:51820 25, KEY3= 192.0.2.1:1 0, ' "$got"

for w in '192.0.2.1:51820 192.0.2.1' '[2001:db8::1]:51820 2001:db8::1' 'vpn.example:1 vpn.example'; do is "ep_addr $w" "${w#* }" "$(ep_addr "${w% *}")"; done
for w in '0=0 s' '119=119 s' '120=2 min' '7199=119 min' '7200=2 h' '100000=27 h'; do is "duration ${w%%=*}" "${w#*=}" "$(duration "${w%%=*}")"; done
for w in 255.255.255.0=24 255.255.255.255=32 255.255.240.0=20 255.128.0.0=9 0.0.0.0=0; do is "netmask_prefix ${w%=*}" "${w#*=}" "$(netmask_prefix "${w%=*}")"; done

# --- the seccomp filter of -4 and -6, byte by byte: every word is one instruction ---
filter() {    # filter MACHINE FAMILY ARCH NR NR-X32 BLOCKED – the parts that differ
    machine=$1
    is "the filter of -$2 on $1" "2000000004000000 15000006$3 2000000000000000 15000100$4 15000003$5 2000000010000000 15000001$6 0600000061000500 060000000000ff7f" \
        "$(seccomp_filter "$2" | od -An -v -tx1 -w8 | tr -d ' ' | xargs)"
}
uname() { echo "$machine"; }
filter x86_64  4 3e0000c0 29000000 29000040 0a000000
filter x86_64  6 3e0000c0 29000000 29000040 02000000
filter aarch64 4 b70000c0 c6000000 c6000040 0a000000
filter aarch64 6 b70000c0 c6000000 c6000040 02000000
machine=riscv64; ! seccomp_filter 4 >/dev/null || complain 'seccomp_filter: a filter for a machine it does not know'

# --- health and reasons ---
health() { paste -sd'|' "$health_dir/x"; }
unset EPOCHSECONDS; EPOCHSECONDS=1000    # from now on an ordinary variable
health_write x stale 'no answer' 900 192.0.2.1:1
is 'health: written' 'state=stale|since=1000|detail=no answer|handshake=900|endpoint=192.0.2.1:1' "$(health)"
is 'health: its mode' 640 "$(stat -c %a "$health_dir/x")"
EPOCHSECONDS=1100; health_write x stale 'still no answer'
is 'health: since stays with the state' 'state=stale|since=1000|detail=still no answer' "$(health)"
inode=$(stat -c %i "$health_dir/x"); touch -d @5 "$health_dir/x"; health_write x stale 'still no answer'
is 'health: nothing new, the same file' "$inode" "$(stat -c %i "$health_dir/x")"
(( $(stat -c %Y "$health_dir/x") > 5 )) || complain 'health: nothing new, but it does not look watched'
health_write x ok $'works\e[2J\nstate=evil'
is 'health: another state, no control characters' 'state=ok|since=1100|detail=works?[2J?state=evil' "$(health)"
health_get x; is 'health_get' 'ok 1100' "$health_state $health_since"
printf 'state=ok\nsince=1+x\n' >"$health_dir/x"; health_get x; is 'health_get: a broken time' "ok $EPOCHSECONDS" "$health_state $health_since"
health_get none; is 'health_get: no file' ' ' "$health_state $health_since"
is 'health: nothing is left over' x "$(ls -A "$health_dir")"
( health_dir=$t/none; health_write x ok y && reason_write x y ) || complain 'health: fails without its directory'
[[ ! -e $t/none ]] || complain 'health: made its directory'

has 'reason: none, but where to look' 'journalctl -u nslanes@x' "$(reason_read x)"
reason_by_result x success; [[ ! -e $health_dir/x.failed ]] || complain 'reason: written after a success'
reason_by_result x timeout; has 'reason: a timeout' 'in time' "$(reason_read x)"
reason_write x $'bad key\e[2J'; reason_by_result x exit-code; has 'reason: the first one stays' 'bad key?[2J' "$(reason_read x)"
is 'reason: the mode of its file' 640 "$(stat -c %a "$health_dir/x.failed")"
rm "$health_dir/x.failed"; reason_by_result x signal; has 'reason: anything else' 'it ended unexpectedly (signal)' "$(reason_read x)"
( unit_tunnel=x; die 'the port is gone' ) 2>/dev/null; has 'reason: die in the unit' 'the port is gone' "$(reason_read x)"

# --- starting and stopping: systemd as it would be ---
declare -A active=() permanent=() used=()    # by tunnel; "proxy:NAME": the service of its proxy
fails='' now=1000
systemctl() {
    local unit=${*: -1} n
    n=${unit#nslanes@} n=${n#nslanes-proxy@} n=${n%.service}
    [[ $unit != nslanes-proxy@* ]] || n=proxy:$n
    case $* in
        *'-P ActiveState'*) echo "${active[$n]:-inactive}" ;;
        *is-active*)        [[ ${active[$n]:-} == active ]] ;;
        *is-enabled*)       [[ -n ${permanent[$n]:-} ]] ;;
        start*)             echo "start $n" >>"$t/calls"
                            [[ $fails != interrupted ]] || exit 130
                            [[ -z $fails ]] || { reason_write "$n" "$fails"; return 1; }
                            active[$n]=active ;;
        stop*)              echo "stop $n" >>"$t/calls"; active[$n]=inactive ;;
        disable*)           echo "disable $n" >>"$t/calls"; permanent[$n]='' ;;
        *)                  complain "systemctl $*" ;;
    esac
}
systemd-run() { echo "watch ${*: -1}" >>"$t/calls"; }
sleep() { now=$(( now + (${1%.*} ? ${1%.*} : 1) )); on_sleep; }    # time passes only here
on_sleep() { :; }
uptime_now() { up_now=$now; }
in_use() { [[ -n ${used[$1]:-} ]]; }
hold() { : >"$held_dir/$1"; }
fresh() { empty "$held_dir"; empty "$runs_dir"; empty "$health_dir"; : >"$t/calls"; }
calls() { paste -sd, "$t/calls"; }
empty "$conf_dir"
for n in warp.conf proton-nl.conf proton-de.conf proton-us.conf ov.ovpn; do : >"$conf_dir/$n"; done
exclusive=(proton)

# up NAME SETUP ARGUMENTS STATUS CALLS MESSAGE – bring_up ARGUMENTS after SETUP; MESSAGE: in $err or among the warnings
up() {
    fresh
    try() { eval "$1"; shift; set -e; bring_up "$@" 2>&1 || { echo "err=$err"; exit 1; }; }
    # shellcheck disable=SC2086    # the arguments are words
    out=$(try "$2" $3); rc=$?
    is "bring_up: $1: status" "$4" "$rc"
    is "bring_up: $1" "$5" "$(calls)"
    if [[ -n $6 ]]; then has "bring_up: $1" "$6" "$out"; else is "bring_up: $1: says nothing" '' "$out"; fi
}
de='active[proton-de]=active'
up 'nothing in the way'        ''                                    warp      0 'start warp,watch warp' ''
up 'it is up already'          'active[warp]=active'                 warp      0 '' ''
up 'another group is no matter' "$de; used[proton-de]=1"             warp      0 'start warp,watch warp' ''
up 'the other one is idle'     "$de"                                 proton-nl 0 'stop proton-de,start proton-nl,watch proton-nl' 'proton-de went down: only one proton-* tunnel'
up 'the other one is starting' 'active[proton-de]=activating'        proton-nl 0 'stop proton-de,start proton-nl,watch proton-nl' 'proton-de went down'
up 'the other one has failed'  'active[proton-de]=failed'            proton-nl 0 'start proton-nl,watch proton-nl' ''
up 'the other one is in use'   "$de; used[proton-de]=1"              proton-nl 1 '' 'proton-de is in use – stop it first: nslanes --stop proton-de'
up '… by its proxy'            "$de; used[proton-de]=1 active[proxy:proton-de]=active" proton-nl 1 '' 'in use (its proxy) – stop it'
up 'the other one is held'     "$de; hold proton-de"                 proton-nl 0 'stop proton-de,start proton-nl,watch proton-nl' 'went down'
up 'a program, the other permanent' "$de; permanent[proton-de]=1"    proton-nl 0 'stop proton-de,start proton-nl,watch proton-nl' 'went down'
up 'the proxy, the other idle' "$de"                                 'proton-nl proxy' 0 'stop proton-de,start proton-nl,watch proton-nl' 'went down'
up 'the proxy, the other held' "$de; hold proton-de"                 'proton-nl proxy' 1 '' 'and proton-de is up'
up 'the proxy, the other permanent' "$de; permanent[proton-de]=1"    'proton-nl proxy' 1 '' 'and proton-de is up'
up 'permanent, the others no more' "$de; permanent[proton-de]=1"     'proton-nl permanent' 0 \
    'stop proton-de,start proton-nl,disable proton-de,disable proton-us,watch proton-nl' 'proton-de no longer starts at boot'
up 'permanent, up already'     'active[proton-nl]=active permanent[proton-us]=1' 'proton-nl permanent' 0 'disable proton-de,disable proton-us' 'proton-us no longer'
up 'permanent, but it fails'   'permanent[proton-us]=1 fails="wrong password"' 'proton-nl permanent' 1 'start proton-nl' 'proton-nl did not start: wrong password'
up 'permanent, but one is in use' "$de; used[proton-de]=1 permanent[proton-de]=1" 'proton-nl permanent' 1 '' 'is in use'
up 'it fails'                  'fails="wrong password"'              warp      1 'start warp' 'warp did not start: wrong password'
# Ctrl+C: an on-demand start is taken back, nobody would watch the tunnel; a permanent one goes on
up 'interrupted'               'fails=interrupted'                   warp      130 'start warp,stop warp' ''
up 'interrupted, permanent'    'fails=interrupted permanent[warp]=1' warp      130 'start warp' ''
# a permanent OpenVPN tunnel is up before it is connected
up 'waits for the connection'  'permanent[ov]=1; on_sleep() { (( now < 1005 )) || health_write ov ok x; (( now < 1006 )) || echo late; }' ov 0 'start ov' ''
up 'it ends while it connects' 'permanent[ov]=1; health_write ov connecting x; on_sleep() { active[ov]=failed; reason_write ov refused; }' ov 1 'start ov' 'did not start: refused'
up 'it is still ending: no stop, it would reach the proxy' 'permanent[ov]=1; health_write ov connecting x; on_sleep() { active[ov]=deactivating; reason_write ov refused; }' ov 1 'start ov' 'did not start: refused'

# the watcher
watch() {    # watch NAME SETUP CALLS ENDS-AT
    fresh
    try() { active[warp]=active; eval "$1"; set -e; used_now warp; reap warp; echo "$now"; }
    out=$(try "$2" 2>&1)
    is "reap: $1" "$3 at $4" "$(calls) at $out"
}
watch 'idle: down after 10 s'      ''                                            'stop warp' 1010
watch 'in use for a while'         'used[warp]=1; on_sleep() { (( now < 1100 )) || used[warp]=; }' 'stop warp' 1108
watch 'used again in between'      'on_sleep() { used[warp]=; (( now != 1008 )) || used[warp]=1; }' 'stop warp' 1018
watch 'held'                       'hold warp'                                   '' 1000
watch 'permanent'                  'permanent[warp]=1'                           '' 1000
watch 'held meanwhile'             'on_sleep() { (( now < 1006 )) || hold warp; }' '' 1006
watch 'held while it waits for the lock' 'try_lock() { hold warp; }'             '' 1010
watch 'used while it waits for the lock' 'try_lock() { (( now > 1010 )) || used[warp]=1; }; unlock() { used[warp]=; }' 'stop warp' 1012
watch 'stopped by somebody else'   'on_sleep() { active[warp]=inactive; }'       '' 1002

reaper() {    # reaper NAME SETUP CALLS
    fresh
    ( active[warp]=active; eval "$2"; set -e; start_reaper warp ) || complain "start_reaper: $1: it failed"
    is "start_reaper: $1" "$3" "$(calls)"
}
reaper 'on demand'        ''                       'watch warp'
is 'start_reaper: the time of the last use' 1000 "$(<"$runs_dir/.used.warp")"
reaper 'held'             'hold warp'              ''
reaper 'permanent'        'permanent[warp]=1'      ''
reaper 'down'             'active[warp]=inactive'  ''
reaper 'one runs already' 'systemd-run() { return 1; }' ''
goes() { fresh; ( active[warp]=active; eval "$1"; goes_down warp ); }
goes '' || complain 'goes_down: an on-demand tunnel stays'
for s in 'hold warp' 'permanent[warp]=1' 'active[warp]=inactive' 'active[warp]=activating'; do ! goes "$s" || complain "goes_down: true although $s"; done

# markers of running commands: those of ended processes go
fresh
: >"$runs_dir/warp.$$"; : >"$runs_dir/warp.99999999"; : >"$runs_dir/warp-2.$$"
has_runs warp || complain 'has_runs: a running command is not seen'
[[ ! -e $runs_dir/warp.99999999 && -e $runs_dir/warp.$$ ]] || complain 'has_runs: the wrong markers were removed'
rm "$runs_dir/warp.$$"; ! has_runs warp || complain 'has_runs: warp-2 counts as warp'

# the lock: one per tunnel, one for the whole exclusive group
flock() { command flock -n "${@: -1}"; }    # nobody waits here
locks() { ( try_lock "$1"; if ( try_lock "$2" ); then echo separate; else echo shared; fi ); }
is 'lock: the same tunnel' shared "$(locks warp warp)"
is 'lock: two tunnels' separate "$(locks warp ov)"
is 'lock: two of a group' shared "$(locks proton-nl proton-de)"
is 'lock: free again after unlock' free "$( lock warp; unlock; ( try_lock warp ) && echo free )"
is 'lock: nobody gets it twice' 'nslanes: another nslanes command is still busy with warp – try again later' "$( lock warp; ( lock warp ) 2>&1 )"

(( bad )) || echo "helper ok"
exit "$bad"
