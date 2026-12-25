#!/bin/bash
# SPDX-License-Identifier: MIT
# sim.sh – the WireGuard watcher of nslanes-helper (watch_wg) against a model of WireGuard's timers (a session lasts 180 s,
# a handshake is tried every 5 s for 90 s) with a made-up clock: hours in a second. It must not call a working server
# dead, not touch a working endpoint, notice a dead server and not loop busily.
# sim.sh            the scenarios, then random mixtures of outages, suspends and clock changes
# sim.sh --one KEEPALIVE SECONDS "T:event;…"     one run, printed: T in seconds, events: net=0 route4=0 (no network),
#                   net=0 (no packets), srv[A]=0 (the server is gone), suspend N, clock N; DNS="ADDR …" for the name;
#                   PEERS="A B" for two peers, each with a server of its own
# shellcheck disable=SC2034,SC2317,SC2329    # variables of the watcher, which is read from the helper below; functions for job
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
if [[ ${1:-} != --one ]]; then
    sim=$PWD/tests/watch/sim.sh bad=0
    export DNS='1.1.1.1 2.2.2.2'
    # job COMMAND… – in the background, as many at once as there are processors
    max=$(nproc) running=0
    job() {
        (( running < max )) || { wait -n || bad=1; running=$(( running - 1 )); }
        "$@" &
        running=$(( running + 1 ))
    }
    # one KEEPALIVE SECONDS EVENTS WANTED|!UNWANTED NAME – a run that breaks (no "ok", an error of bash) is never as expected
    one() {
        local out
        out=$("$sim" --one "$1" "$2" "$3" 2>&1)
        [[ $out == *'] ok: '* && $out != *'sim.sh: line '* && $out != *'watch.sh: line '* ]] &&
            if [[ $4 == '!'* ]]; then [[ ! $out =~ ${4#!} ]]; else [[ $out =~ $4 ]]; fi && return 0
        printf 'sim.sh: %s (keepalive %s): not as expected (%s)\n%s\n' "$5" "$1" "$4" "$(tail -n 15 <<<"$out")"
        return 1
    }
    scenario() { job one "$3" "$4" "$5" "$2" "$1"; }    # scenario NAME WANTED|!UNWANTED KEEPALIVE SECONDS EVENTS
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
        # two peers: the health file shows the one that does worst, the other one is left alone
        PEERS='A B' scenario 'two peers that work' '!stale|offline|ENDPOINT|busy|WARN' $k 7200 ''
        PEERS='A B' scenario 'the first of two is dead' 'stale: peer 1 of 2, a\.x: ' $k 1500 '100:srv[A]=0'
        PEERS='A B' scenario 'the second of two is dead' 'stale: peer 2 of 2, b\.x: ' $k 1500 '100:srv[B]=0'
        PEERS='A B' scenario 'the working one of two is left alone' '!ENDPOINT A|peer 1 of 2, a\.x: no answer|busy' $k 3000 '100:srv[B]=0'
        PEERS='A B' scenario 'two peers, the dead one is back' 'stale: peer 2 .*\] ok' $k 1500 '100:srv[B]=0;900:srv[B]=1'
        PEERS='A B' scenario 'the server of the second one moves' 'ENDPOINT B 1\.1\.1\.1:51820 -> 2\.2\.2\.2:51820.*\] ok' $k 1200 '100:good[B]=2.2.2.2:51820'
    done
    # random runs, the same every time
    random() {
        local k=$1 seed=$2 ev='' t=100 d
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
        job one "$k" 5500 "$ev" '!stale|ENDPOINT|busy' "random run $seed: $ev"
    }
    # an outage shorter than a session that ends just before a look: every second of the interval (30 s) counts, and every
    # length meets each of them
    outage() { job one "$1" $(( $2 + $3 + 250 )) "$2:net=0 route4=0;$(( $2 + $3 )):net=1 route4=1" '!stale|ENDPOINT' "an outage of $3 s from $2"; }
    for k in 0 25; do
        for (( n = 1; n <= ${SIM_RUNS:-24}; n++ )); do random $k $n; done
        for (( n = 100; n < 220; n++ )); do
            if (( (n - 100) / 30 % 2 )); then lengths=(120 180); else lengths=(150 200); fi
            for d in "${lengths[@]}"; do outage $k $n "$d"; done
        done
    done
    for (( ; running; running-- )); do wait -n || bad=1; done
    (( bad )) || echo "watcher ok"
    exit "$bad"
fi

keepalive=$2 end=$3 events=$4
# the watcher itself, as it is in the helper
# shellcheck source=/dev/null
. src/helper/35-watch.sh
unset EPOCHSECONDS    # from now on an ordinary variable
boot=1000 mono=0 EPOCHSECONDS=1800000000 net=1 route4=1 loops=0 said='' conf_dir=/nowhere
# the peers: when the session began, the last handshake, packets, tries of a handshake; srv: answers, good: its address
read -ra peers <<<"${PEERS:-A}"
declare -A birth=() hs=() rx=() try=() next=() ka=() ep=() srv=() good=() event=()
for p in "${peers[@]}"; do
    birth[$p]=-99999 hs[$p]=0 rx[$p]=0 try[$p]=0 next[$p]=0 ka[$p]=0 ep[$p]=1.1.1.1:51820 srv[$p]=1 good[$p]=1.1.1.1:51820
done
IFS=';' read -ra list <<<"$events"
times=()    # of the events, in their order
for e in "${list[@]}"; do event[${e%%:*}]+="${e#*:};" times+=("${e%%:*}"); done
at() { echo "[$(( boot - 1000 ))s]"; }
printable() { printf '%s' "$1"; }
warn() { echo "$(at) WARN $*"; }
uptime_now() { up_now=$boot; }
has_route() { (( route4 )); }
has_default_route() { (( route4 )); }
timeout() { shift; "$@"; }
getent() { local a; for a in $DNS; do echo "$a STREAM x"; done; }
wg-quick() {
    local p
    for p in "${peers[@]}"; do
        printf '[Peer]\nPublicKey = %s\nEndpoint = %s.x:51820\n' "$p" "${p,}"
        (( ! keepalive )) || echo "PersistentKeepalive = $keepalive"
    done
}
suspend() { boot=$(( boot + $1 )) EPOCHSECONDS=$(( EPOCHSECONDS + $1 )); }
clock() { EPOCHSECONDS=$(( EPOCHSECONDS + $1 )); }
send() { (( boot - birth[$1] < 120 || try[$1] )) || try[$1]=1 next[$1]=$mono; }    # a packet: a handshake first when needed
nsenter() {
    local p
    shift 2
    if [[ $1 == sh ]]; then
        echo @latest-handshakes; for p in "${peers[@]}"; do echo "$p ${hs[$p]}"; done
        echo @endpoints; for p in "${peers[@]}"; do echo "$p ${ep[$p]}"; done
        echo @transfer; for p in "${peers[@]}"; do echo "$p ${rx[$p]} 0"; done
    elif [[ $6 == endpoint ]]; then echo "$(at) ENDPOINT $5 ${ep[$5]} -> $7"; ep[$5]=$7
    elif [[ $7 != 0 ]]; then send "$5"; fi
}
health_write() { [[ $2 == "$said" ]] || echo "$(at) $2: $3"; said=$2; }
watch_sleep() {
    local left=$1 step p
    loops=$(( loops + 1 ))
    while (( left )); do
        # on to the next second in which something happens
        step=$left
        (( ! ${#times[@]} || times[0] - mono >= step )) || step=$(( times[0] - mono ))
        for p in "${peers[@]}"; do
            (( ! keepalive || ka[$p] - mono >= step )) || step=$(( ka[$p] - mono ))
            (( ! try[$p] || next[$p] - mono >= step )) || step=$(( next[$p] - mono ))
        done
        (( step > 0 )) || step=1
        left=$(( left - step )) mono=$(( mono + step )) boot=$(( boot + step )) EPOCHSECONDS=$(( EPOCHSECONDS + step ))
        for p in "${peers[@]}"; do
            (( ! keepalive || mono < ka[$p] )) || { send "$p"; ka[$p]=$(( mono + keepalive )); }
            (( try[$p] && mono >= next[$p] )) || continue
            if (( srv[$p] && net )) && [[ ${ep[$p]} == "${good[$p]}" ]]; then
                birth[$p]=$boot hs[$p]=$EPOCHSECONDS rx[$p]=$(( rx[$p] + 92 )) try[$p]=0
            elif (( try[$p] > 18 )); then try[$p]=0
            else try[$p]=$(( try[$p] + 1 )) next[$p]=$(( mono + 5 )); fi
        done
        while (( ${#times[@]} && times[0] <= mono )); do
            [[ -z ${event[$mono]:-} ]] || { echo "$(at) event ${event[$mono]}"; eval "${event[$mono]}"; event[$mono]=; }
            times=("${times[@]:1}")
        done
    done
    if (( mono >= end )); then
        (( loops < end / 5 )) || echo "busy: $loops looks in $end s"
        exit 0
    fi
}
watch_wg A
