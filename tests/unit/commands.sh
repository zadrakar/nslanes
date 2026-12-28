#!/bin/bash
# SPDX-License-Identifier: MIT
# commands.sh – the whole command nslanes with its options, as a script or a user calls it, with the stand-in helper and
# made-up tunnels of tests/menu/world.sh: messages, exit status, what the helper is asked for, and what the program in the
# tunnel gets. No root, no tunnels. (The menu: tests/menu; single functions: client.sh.)
# shellcheck disable=SC2016,SC2154,SC2317,SC2329    # expanded in the programs; T; the trap
set -uo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/nslanes-commands.XXXXXX")
cleanup() {
    local p
    while read -r p; do kill -KILL "$p" 2>/dev/null; done < <(cat "$T"/progs/* 2>/dev/null)
    rm -rf "${T:?}"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
# shellcheck source=tests/menu/world.sh
. "$here/tests/menu/world.sh"
world "$here"
tunnel home conf; tunnel nord ovpn; tunnel cable link; tunnel bad conf; tunnel two conf; tunnel two ovpn
bad=0 nl=$'\n'
complain() { echo "commands.sh: $*" >&2; bad=1; }
is() { [[ $3 == "$2" ]] || complain "$1: expected '$2', got '$3'"; }
has() { [[ $3 == *"$2"* ]] || complain "$1: expected something with '$2', got '$3'"; }
# n ARGUMENTS… – nslanes without a terminal; sets rc, out, err and calls
n() {
    : >"$T/calls"
    out=$(nslanes_env "${more[@]}" "$T/bin/nslanes" "$@" 2>"$T/err" </dev/null); rc=$?
    err=$(<"$T/err") calls=$(<"$T/calls")
}
more=()
fails() { n "${@:3}"; is "$1: status" 1 "$rc"; has "$1" "$2" "$err"; is "$1: the helper is not asked for anything" '' "$calls"; }
up() { echo active >"$T/active/$1"; : >"$T/netns/$1"; }
program() {    # program TUNNEL [COMMAND…] – something runs in it; sets pid
    up "$1"
    if (( $# > 1 )); then "${@:2}" >/dev/null 2>&1 & else sleep 60 & fi
    pid=$!
    disown "$pid"    # no word from bash when it is killed
    echo "$pid" >"$T/progs/$1"
}
running() { kill -0 "$1" 2>/dev/null; }

# --- used in the wrong way ---
fails 'an unknown option' 'unknown option --nonsense (nslanes --help)' --nonsense
fails 'an unknown short option' 'unknown option -x' -x home true
fails 'both families' 'either -4 or -6' -4 -6 home true
fails 'both families, the other way' 'either -4 or -6' --ipv6 --ipv4 home true
fails 'no tunnel' 'which tunnel? (bad home nord two cable)' -4
fails 'an unknown tunnel' "unknown tunnel 'nothere' (available: bad home nord two cable)" --start nothere
fails 'the family after the tunnel' 'goes before the tunnel: nslanes -4 home curl …' home -4 curl
fails 'an option after the tunnel' '--stop is not a command' home --stop
for w in start stop status permanent proxy port list help version; do fails "$w without --" "did you mean: nslanes --$w home" "$w" home; done
fails '--start alone' 'usage: nslanes --start TUNNEL' --start
fails '--start with two' 'usage:' --start home nord
fails '--stop alone' 'usage: nslanes --stop [-y] TUNNEL' --stop
fails '--stop -y alone' 'usage:' --stop -y
fails '--stop with two' 'usage:' --stop home nord
fails '--stop, -y, with two' 'usage:' --stop home -y nord
fails '--permanent alone' 'usage: nslanes --permanent TUNNEL on|off' --permanent home
fails '--permanent, neither on nor off' 'usage:' --permanent home yes
fails '--proxy, neither on nor off' 'usage: nslanes --proxy' --proxy home yes
fails '--proxy, too much' 'usage:' --proxy home on x
fails '--port alone' 'usage: nslanes --port' --port cable
fails '--port, neither keep nor share' 'usage:' --port cable on
fails '--port of a VPN tunnel' 'home is not a network port' --port home share
for w in status list version; do fails "--$w with more" "usage: nslanes --$w" "--$w" home; done

# --- what only tells something ---
n --help; is '--help' '0||' "$rc|$err|$calls"; has '--help' 'run programs through VPN tunnels' "$out"
n -h; has '-h' 'run programs through VPN tunnels' "$out"
n --list; is '--list' "0|bad home nord two cable" "$rc|$(xargs <<<"$out")"
n; has 'without anything: the overview' 'TUNNEL  TYPE' "$out"; first=$out
n --status; is '--status is the same' "$first" "$out"
n --version; is '--version' "0|nslanes 0.0.0-test${nl}helper 0.0.0-test api 4${nl}-4/-6: available" "$rc|$out"
: >"$T/no-ipv6"; n --version; rm "$T/no-ipv6"
has '--version, no IPv6' "-4: available${nl}-6: not available (the kernel has no IPv6)" "$out"

# --- the helper cannot be used ---
: >"$T/old-helper"; fails 'an older helper' 'the installed helper is older than nslanes' home true; rm "$T/old-helper"
: >"$T/no-sudo"
stand_in id <<<'case $1 in -nG) echo "users $(cat "$T/groups" 2>/dev/null)" ;; *) echo tester ;; esac'
stand_in getent <<<'cat "$T/getent" 2>/dev/null'
fails 'not in the group' 'you are not in the group nslanes: sudo usermod -aG nslanes tester' home true
echo 'nslanes:x:9:other,tester' >"$T/getent"; fails 'in the group since this login' 'this session started before – log in again' home true
echo 'nslanes:x:9:tester2' >"$T/getent"; fails 'somebody with a longer name is in the group' 'you are not in the group' home true
echo nslanes >"$T/groups"; fails 'in the group, but sudo refuses' 'is /etc/sudoers.d/50-nslanes missing?' home true
rm "$T/no-sudo" "$T/bin/id" "$T/bin/getent"
mv "$T/bin/nslanes-helper" "$T/helper"; fails 'no helper' 'is not installed completely' home true; mv "$T/helper" "$T/bin/nslanes-helper"

# --- a program in the tunnel ---
n home sh -c 'printf "<%s>" "$NSLANES_TUNNEL" "${NSLANES_IP-none}" "$@"; exit 42' sh 'a  b' '' '*'
is 'a program: its arguments and exit status' '42|<home><none><a  b><><*>|' "$rc|$out|$err"
has 'a program: through the helper' "run home $T/bin/nslanes --inside $T/home/nslanes-env." "$calls"
left() { compgen -G "$T/home/nslanes-*"; }
is 'a program: no file with the environment is left' '' "$(left)"
more=(SECRET=x NSLANES_IP=6 NSLANES_ERRFILE=/x); n home env; more=()
is "a program: the caller's variables, but not those of nslanes" 'NSLANES_TUNNEL=home|SECRET=x' "$(grep -E '^(SECRET|NSLANES_)' <<<"$out" | sort | paste -sd'|')"
# ibus on an abstract socket, which cannot be reached from a tunnel: through its portal; a value of the caller's stays
portal() { n home sh -c 'echo "${IBUS_USE_PORTAL-unset}"'; is "ibus, $1" "0|$2" "$rc|$out"; }
portal 'none runs' unset
abstract() {    # abstract NAME – somebody listens on @NAME; sets ibus_pid
    python3 -c 'import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.bind("\0" + sys.argv[1]); s.listen(); time.sleep(60)' "$1" & ibus_pid=$!
    disown "$ibus_pid"
    for (( i = 0; i < 50; i++ )); do grep -qF " @$1" /proc/net/unix && return; sleep 0.1; done
    complain "no abstract socket $1"
}
abstract "$T/home/.cache/ibus/dbus-test"; portal 'an abstract socket' 1
more=(IBUS_USE_PORTAL=); portal 'an abstract socket, set by the caller' ''; more=()
more=(XDG_CACHE_HOME="$T/cache"); portal 'an abstract socket, a terminal with another XDG_CACHE_HOME' 1
kill "$ibus_pid"; abstract "$T/cache/ibus/dbus-test"; portal 'an abstract socket in XDG_CACHE_HOME' 1; more=()
portal 'an abstract socket of somebody else' unset
kill "$ibus_pid"
n -4 home sh -c 'echo $NSLANES_IP'; is '-4' "4|only -4" "$out|${calls:0:7}"
n --ipv6 home sh -c 'echo $NSLANES_IP'; is '--ipv6' "6|only -6" "$out|${calls:0:7}"
n home sh -c 'echo said >&2; exit 125'; is 'a program that ends with 125 itself' '125|said' "$rc|$err"
is 'the umask' 0027 "$(umask 027; nslanes_env "$T/bin/nslanes" home sh -c umask 2>&1 </dev/null)"
stand_in mktemp <<<'f=$(/usr/bin/mktemp "$@"); stat -c %a "$f" >"$T/mode"; echo "$f"'
(umask 0; nslanes_env "$T/bin/nslanes" home true </dev/null); rm "$T/bin/mktemp"
is 'nobody else can read the environment' 600 "$(<"$T/mode")"
# somebody else's runtime directory (after su) is not used
more=(XDG_RUNTIME_DIR=/); n home true; more=(); is "somebody else's runtime directory" 0 "$rc"; has "somebody else's runtime directory: /tmp" '/tmp/nslanes-env.' "$calls"
n home; is 'without a command: status' 0 "$rc"; has 'without a command: the shell' "--inside-shell $T/home/nslanes-env" "$calls"
has 'without a command: your shell' "$T/bin/shell" "$calls"
n home nosuchcommand; is 'a command that does not exist' '127|nslanes: command not found: nosuchcommand|' "$rc|$err|$calls"
# the helper's own error: 1 instead of 125, said once, and as a notification for a program from a launcher
stand_in notify-send <<<'echo "${*: -1}" >>"$T/notified"'
n nothere true; is "the helper's error" "1|nslanes: unknown tunnel 'nothere'|unknown tunnel 'nothere'" "$rc|$err|$(<"$T/notified")"
is "the helper's error: no file is left" '' "$(left)"
nslanes_env "$T/bin/nslanes" home sleep 30 </dev/null >/dev/null 2>&1 & p=$!
outer='' inner=''; for (( i = 0; i < 50; i++ )); do outer=$(pgrep -P "$p") && inner=$(pgrep -P "$outer" -x sleep) && break; sleep 0.1; done
[[ -n $inner ]] || complain 'nslanes is told to end: the program does not run'
# bash runs its trap when the program has ended
kill -TERM "${outer:-$p}"; [[ -z $inner ]] || kill "$inner"; wait "$p"; is 'nslanes is told to end' 143 "$?"
is 'nslanes is told to end: no file is left' '' "$(left)"
n nothere firefox; is 'Firefox in an unknown tunnel' 1 "$rc"; [[ ! -e $T/home/.mozilla ]] || complain 'Firefox in an unknown tunnel: a profile was made'

# --- up and down ---
rm -f "$T"/active/* "$T"/run/held/*
n --start home; is '--start' '0|home is up until you stop it|start home' "$rc|$out|$calls"
n --start bad; is '--start fails' '1||nslanes: bad: the server did not answer in time' "$rc|$out|$err"
n --stop home; is '--stop' '0|home is down|stop home' "$rc|$out|$calls"
n --permanent home on; is '--permanent on' '0|home is up and starts at every boot|enable home' "$rc|$out|$calls"
n --start home; has '--start of a permanent one' 'home is up (permanent: it also starts at every boot)' "$out"
n --permanent home off; is '--permanent off, it is up' '0|home no longer starts at boot; it stays up until you stop it|disable home' "$rc|$out|$calls"
n --permanent home on; n --stop home; is '--stop of a permanent one' 'home is down, it starts again at boot' "$out"
n --permanent home off; is '--permanent off, it is down' 'home no longer starts at boot' "$out"
printf 'state=stale\ndetail=no answer\n' >"$T/stale"
cp "$T/bin/nslanes-helper" "$T/helper"
sed -i 's|^    printf .state=ok.*|    cat "$T/stale" >"$T/run/health/$t"|' "$T/bin/nslanes-helper"
n --start home; cp "$T/helper" "$T/bin/nslanes-helper"
is '--start, the server does not answer' '0||nslanes: home is up until you stop it, but has no connection yet: no answer' "$rc|$out|$err"
n --stop home

# programs in the tunnel: nobody can answer without a terminal; -y ends them, first with TERM
program home; n --stop home
is '--stop, a program runs' "1||nslanes: in home runs: sleep – to end that too: nslanes --stop -y home|" "$rc|$out|$err|$calls"
running "$pid" || complain '--stop: the program was ended, and nobody said so'
n --stop -y home; is '--stop -y' '0|home is down|stop home' "$rc|$out|$calls"
! running "$pid" || complain '--stop -y: the program still runs'
program home; n --stop home -y; is '--stop TUNNEL -y' '0|home is down' "$rc|$out"
# one that ignores everything is killed after ten seconds (looked at again at the end); a shell, which ignores TERM too, is
# told to hang up
program nord python3 -c 'import signal, time
for s in signal.SIGTERM, signal.SIGHUP: signal.signal(s, signal.SIG_IGN)
time.sleep(60)'
stubborn_pid=$pid; sleep 0.5
nslanes_env "$T/bin/nslanes" --stop -y nord >"$T/stubborn" 2>&1 </dev/null & stubborn=$!
program home bash -c 'trap "" TERM; while :; do sleep 0.2; done'; sleep 0.3
SECONDS=0; n --stop -y home; is '--stop -y, a shell' '0|home is down' "$rc|$out"
(( SECONDS < 8 )) || complain "--stop -y: a shell took $SECONDS s"
# in a terminal it asks
asks() {    # asks ANSWER – sets rc, out
    local command
    command=$(printf '%q ' env -i "HOME=$T/home" "PATH=$T/bin:/usr/bin:/bin" TERM=dumb LC_ALL=C.UTF-8 "$T/bin/nslanes" --stop home)
    out=$(printf '%s\n' "$1" | script -qec "$command" /dev/null); rc=$?
}
program home; asks n; is '--stop asks, no: status' 1 "$rc"; has '--stop asks' 'Stop home? This ends sleep. [y/N]' "$out"
running "$pid" || complain '--stop asks: the program was ended after a no'
asks ''; is '--stop asks, Enter is a no' 1 "$rc"
asks y; is '--stop asks, yes: status' 0 "$rc"; has '--stop asks, yes' 'home is down' "$out"

# --- the menu ends in the middle of a loop that reads something else (Ctrl+C): the terminal is as before ---
{ sed -n '/^menu_resume() /,/^}/p' "$here/src/client/40-menu.sh"
  echo 'before=$(stty -g)
( tty_saved=$before; trap menu_suspend EXIT; menu_resume; while read -r _; do exit 0; done <<<x ); echo "rc=$?"
[[ $(stty -g) == "$before" ]] && echo restored'; } >"$T/ends"
out=$(script -qec "bash $T/ends" /dev/null </dev/null | tr -d '\r')
is 'the menu ends inside a loop' "rc=0 restored" "$(grep -oE 'rc=.*|restored' <<<"$out" | xargs)"

# --- proxies and ports ---
n --proxy; is '--proxy, none is on' '0|no proxy is on (nslanes --proxy TUNNEL on)' "$rc|$out"
n --proxy home; is '--proxy of one that is off' 'the proxy of home is off (nslanes --proxy home on)' "$out"
n --proxy home on; is '--proxy on' '0|proxy for home: socks5h://127.0.0.1:1081|proxy-on home' "$rc|$out|$calls"
n --proxy; is '--proxy lists' 'home         socks5h://127.0.0.1:1081  listening' "$out"
n --proxy nord; is '--proxy of another one' 'the proxy of nord is off (nslanes --proxy nord on)' "$out"
up home; n --stop home; is '--stop with a proxy' 'home is down (its proxy is paused: nslanes --start home resumes it)' "$out"
n --proxy; has '--proxy, paused' '1081  paused' "$out"
n --proxy home off; is '--proxy off' '0|proxy for home is off|proxy-off home' "$rc|$out|$calls"
n --port; is '--port lists' 'cable        only for nslanes' "$out"
n --port cable share; is '--port share' '0|port cable share' "$rc|$calls"
n --port; is '--port lists a shared one' 'cable        shared: the main network uses the port while no tunnel has it' "$out"

# --- a tunnel whose configuration has been removed: it can be stopped and switched off, nothing else ---
tunnel gone conf; up gone; : >"$T/enabled/gone"; rm "$T/tunnels/gone.conf"
fails 'removed: --start' "unknown tunnel 'gone'" --start gone
fails 'removed: --permanent on' "unknown tunnel 'gone'" --permanent gone on
n --permanent gone off; is 'removed: --permanent off' '0|gone no longer starts at boot|disable gone' "$rc|$out|$calls"
n --stop -y gone; is 'removed: --stop' '0|gone is down|stop gone' "$rc|$out|$calls"
fails 'removed and down: --stop' "unknown tunnel 'gone'" --stop gone

wait "$stubborn"; is '--stop -y, a program that ignores TERM' '0|nord is down' "$?|$(<"$T/stubborn")"
! running "$stubborn_pid" || complain '--stop -y: a program that ignores TERM still runs'
rm -f "$T"/tunnels/*
fails 'no tunnels: --start' 'there are no tunnels yet' --start home
fails 'no tunnels: -4' 'there are no tunnels yet' -4
n --list; is 'no tunnels: --list' '0||' "$rc|$out|$err"
n --port; has 'no network ports' 'there are no network ports' "$err"

(( bad )) || echo "commands ok"
exit "$bad"
