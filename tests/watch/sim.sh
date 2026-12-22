#!/bin/bash
# SPDX-License-Identifier: MIT
# sim.sh – the WireGuard watcher of nslanes-helper (watch_wg) against a model of WireGuard's timers (a session lasts 180 s,
# a handshake is tried every 5 s for 90 s) with a made-up clock: hours in a second. It must not call a working server
# dead, not touch a working endpoint, notice a dead server and not loop busily.
# sim.sh            the scenarios, then random mixtures of outages, suspends and clock changes
# sim.sh --one KEEPALIVE SECONDS "T:event;…"     one run, printed: T in seconds, events: net=0 route4=0 (no network),
#                   net=0 (no packets), srv[A]=0 (the server is gone), suspend N, clock N; DNS="ADDR …" for the name
# shellcheck disable=SC2034    # variables of the watcher, which is read from the helper below
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
if [[ ${1:-} != --one ]]; then
    sim=$PWD/tests/watch/sim.sh bad=0
    export DNS='1.1.1.1 2.2.2.2'
    # scenario NAME WANTED|!UNWANTED KEEPALIVE SECONDS EVENTS
    scenario() {
        local out
        out=$("$sim" --one "$3" "$4" "$5" 2>&1)
        if [[ $2 == '!'* ]]; then [[ ! $out =~ ${2#!} ]]; else [[ $out =~ $2 ]]; fi ||
            { echo "sim.sh: $1 (keepalive $3): not as expected ($2)"; tail -n 15 <<<"$out"; bad=1; }
    }
    for k in 0 25; do
        scenario 'idle for six hours' '!stale|offline|ENDPOINT|busy|WARN' $k 21600 ''
        scenario 'a dead server is noticed' '\[[1-6][0-9][0-9]s\] stale' $k 700 '100:srv[A]=0'
        scenario 'and is ok when it is back' 'stale.*\] ok' $k 1500 '100:srv[A]=0;900:srv[A]=1'
        scenario 'suspended for a night, Wi-Fi back after 40 s' '!stale|ENDPOINT' $k 700 '100:net=0;101:suspend 28800;141:net=1'
        scenario 'no network: offline, nothing touched' '!stale|ENDPOINT' $k 4500 '100:net=0 route4=0;3700:net=1 route4=1'
        scenario 'no network is shown' 'offline' $k 900 '100:net=0 route4=0'
        scenario 'the clock set back' '!stale|ENDPOINT' $k 900 '100:clock -7200'
        scenario 'the clock set forward' '!stale|ENDPOINT' $k 900 '100:clock 7200'
        scenario 'a dead server while the clock is set back' 'stale' $k 1500 '100:srv[A]=0;150:clock -7200'
        scenario 'the server moves' 'ENDPOINT A 1\.1\.1\.1:51820 -> 2\.2\.2\.2:51820.*\] ok' $k 1200 '100:good[A]=2.2.2.2:51820'
    done
    # random runs, the same every time
    random() {
        local k=$1 seed=$2 ev='' t=100 d out
        RANDOM=$seed
        while (( t < 5000 )); do
            t=$(( t + RANDOM % 600 + 5 ))
            case $(( RANDOM % 5 )) in
                0) ev+="$t:suspend $(( RANDOM % 4000 + 1 ));" ;;
                1) d=$(( RANDOM % 300 + 1 )); ev+="$t:net=0 route4=0;$(( t + d )):net=1 route4=1;"; t=$(( t + d )) ;;
                2) ev+="$t:clock $(( RANDOM % 4000 + 11 ));" ;;
                3) ev+="$t:clock -$(( RANDOM % 4000 + 11 ));" ;;
                4) ev+="$t:clock $(( RANDOM % 20 - 10 ));" ;;
            esac
        done
        out=$("$sim" --one "$k" 5500 "$ev")
        [[ ! $out =~ stale|ENDPOINT|busy ]] || { echo "sim.sh: random run $seed (keepalive $k): $ev"; grep -m3 'stale\|ENDPOINT\|busy' <<<"$out"; return 1; }
    }
    # an outage shorter than a session that ends just before a look: every second of the interval counts
    outage() {
        local out
        out=$("$sim" --one "$1" 900 "$2:net=0 route4=0;$(( $2 + $3 )):net=1 route4=1")
        [[ ! $out =~ stale|ENDPOINT ]] || { echo "sim.sh: an outage of $3 s from $2 (keepalive $1)"; grep -m3 'stale\|ENDPOINT' <<<"$out"; return 1; }
    }
    pids=()
    for k in 0 25; do
        for w in 0 1 2 3; do
            ( rc=0; for (( n = w; n < ${SIM_RUNS:-24}; n += 4 )); do random $k $(( n + 1 )) || rc=1; done
              for (( n = 100 + w; n < 240; n += 4 )); do
                  for d in 120 150 180 200; do outage $k $n $d || rc=1; done
              done; exit $rc ) &
            pids+=($!)
        done
    done
    for p in "${pids[@]}"; do wait "$p" || bad=1; done
    (( bad )) || echo "watcher ok"
    exit "$bad"
fi

keepalive=$2 end=$3 events=$4
# the watcher itself, as it is in the helper
eval "$(sed -n '/^declare -A p_conf=/,/^# --- the tunnel itself/p' nslanes-helper)"
unset EPOCHSECONDS    # from now on an ordinary variable
boot=1000 mono=0 EPOCHSECONDS=1800000000 net=1 route4=1 loops=0 shown='' conf_dir=/nowhere
# the peer A: when its session began, its handshake, packets, tries of a handshake; srv: answers, good: its address
declare -A birth=([A]=-99999) hs=([A]=0) rx=([A]=0) try=([A]=0) next=([A]=0) ka=([A]=0) ep=([A]=1.1.1.1:51820)
declare -A srv=([A]=1) good=([A]=1.1.1.1:51820) event=()
IFS=';' read -ra list <<<"$events"
for e in "${list[@]}"; do event[${e%%:*}]+="${e#*:};"; done
at() { echo "[$(( boot - 1000 ))s]"; }
printable() { printf '%s' "$1"; }
warn() { echo "$(at) WARN $*"; }
uptime_now() { up_now=$boot; }
has_route() { (( route4 )); }
has_default_route() { (( route4 )); }
timeout() { shift; "$@"; }
getent() { local a; for a in $DNS; do echo "$a STREAM x"; done; }
wg-quick() {
    printf '[Peer]\nPublicKey = A\nEndpoint = vpn.x:51820\n'
    (( ! keepalive )) || echo "PersistentKeepalive = $keepalive"
}
suspend() { boot=$(( boot + $1 )) EPOCHSECONDS=$(( EPOCHSECONDS + $1 )); }
clock() { EPOCHSECONDS=$(( EPOCHSECONDS + $1 )); }
send() { (( boot - birth[A] < 120 || try[A] )) || try[A]=1 next[A]=$mono; }    # a packet: a handshake first when needed
nsenter() {
    shift 2
    if [[ $1 == sh ]]; then
        printf '@latest-handshakes\nA %s\n@endpoints\nA %s\n@transfer\nA %s 0\n' "${hs[A]}" "${ep[A]}" "${rx[A]}"
    elif [[ $6 == endpoint ]]; then echo "$(at) ENDPOINT $5 ${ep[A]} -> $7"; ep[A]=$7
    elif [[ $7 != 0 ]]; then send; fi
}
health_write() { [[ $2 == "$shown" ]] || echo "$(at) $2: $3"; shown=$2; }
watch_sleep() {
    local i
    loops=$(( loops + 1 ))
    for (( i = 0; i < $1; i++ )); do
        mono=$(( mono + 1 )) boot=$(( boot + 1 )) EPOCHSECONDS=$(( EPOCHSECONDS + 1 ))
        (( ! keepalive || mono < ka[A] )) || { send; ka[A]=$(( mono + keepalive )); }
        if (( try[A] && mono >= next[A] )); then
            if (( srv[A] && net )) && [[ ${ep[A]} == "${good[A]}" ]]; then
                birth[A]=$boot hs[A]=$EPOCHSECONDS rx[A]=$(( rx[A] + 92 )) try[A]=0
            elif (( try[A] > 18 )); then try[A]=0
            else try[A]=$(( try[A] + 1 )) next[A]=$(( mono + 5 )); fi
        fi
        [[ -z ${event[$mono]:-} ]] || { echo "$(at) event ${event[$mono]}"; eval "${event[$mono]}"; }
    done
    if (( mono >= end )); then
        (( loops < end / 5 )) || echo "busy: $loops looks in $end s"
        exit 0
    fi
}
watch_wg A
