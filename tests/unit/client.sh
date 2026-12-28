#!/bin/bash
# SPDX-License-Identifier: MIT
# client.sh – single functions of the command nslanes without root, sudo or tunnels: how a program gets its environment
# (--inside), Firefox profiles, texts, and what is made of the state files, units and processes.
# shellcheck disable=SC2016,SC2030,SC2031,SC2034,SC2154,SC2317,SC2329    # variables and functions of nslanes, which is read below
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
export LC_ALL=C.UTF-8
t=$(mktemp -d) && trap 'rm -rf "${t:?}"' EXIT
set --
# shellcheck source=/dev/null
for part in src/client/[0-8]*.sh; do . "$part"; done
set +e

bad=0 nl=$'\n'
complain() { echo "client.sh: $*" >&2; bad=1; }
is() { [[ $3 == "$2" ]] || complain "$1: expected '$2', got '$3'"; }                # is NAME WANTED GOT
has() { [[ $3 == *"$2"* ]] || complain "$1: expected something with '$2', got '$3'"; }
# never the real ones
h() { complain "the helper was called: $*"; }
sudo() { complain "sudo was called: $*"; }
notify-send() { complain "notify-send was called: $*"; }

# --- --inside: the program gets the environment of the caller, byte by byte ---
echo "touch '$t/ran'" >"$t/bash_env"
environment=(
    A=1 EMPTY= EQUALS=a=b=c 'SPACES=  a  b ' 'GLOB=* ?' $'QUOTES="\'`$(x)\\' $'NEWLINES=\na\n\nb\n' $'BYTES=\xff\xfe\xc3 \x01\x02\x7f\e[0m'
    a.b=dot a-b=dash '1=digit' $'BASH_FUNC_f%%=() {  echo hi\n}' lower=x
    # these mean something to bash
    IFS=xyz UID=5 EUID=7 PPID=1 "BASH_ENV=$t/bash_env" "ENV=$t/bash_env" BASH_VERSION=1 SHELLOPTS=noglob BASHOPTS=x POSIXLY_CORRECT=1
    SHLVL=7 _=/usr/bin/x PWD=/nowhere OLDPWD=/before RANDOM=5 SRANDOM=5 SECONDS=3 EPOCHSECONDS=1 LINENO=9 GROUPS=2 FUNCNAME=f DIRSTACK=x
    PIPESTATUS=9 OPTIND=5 OPTARG=x HISTCMD=1 HISTFILE=/h TMOUT=1 REPLY=x COLUMNS=5 LINES=5 PS4=x CDPATH=/ GLOBIGNORE=x HOSTNAME=h MAPFILE=m
    LANG=cs_CZ.UTF-8 LC_ALL=xx_YY LC_TIME=x TZ=Asia/Tokyo PATH=/usr/bin:/bin:/x HOME=/nowhere
    # and these to the inner step itself
    nsl_vars=1 nsl_v=2 nsl_n=3 nsl_rest=4 nsl_own=5 nsl_step=6 NSLANES_TUNNEL=warp NSLANES_IP=4
)
many=(); for (( i = 0; i < 3000; i++ )); do many+=("V$i=value $i"); done
# inside COMMAND… – as the helper runs it, with $environment (and the umask 027) for the command
inside() {
    printf '%s\0' NSLANES_UMASK=0027 "${environment[@]}" >"$t/env"
    env -i HOME=/root USER=x LOGNAME=x SHELL=/bin/sh PATH=/usr/bin:/bin "${header:-src/client/00-header.sh}" --inside "$t/env" "$@"
}
# same NAME FILE – FILE has the entries of $environment, in any order
same() {
    cmp -s <(printf '%s\0' "${environment[@]}" | sort -z) <(sort -z "$2") && return 0
    complain "--inside: $1: the environment is another one (< wanted, > got):
$(diff <(for e in "${environment[@]}"; do printf '%q\n' "$e"; done | sort) <(while IFS= read -rd '' e; do printf '%q\n' "$e"; done <"$2" | sort) | grep '^[<>]' | head -n 5)"
}
cp src/client/00-header.sh "$t/header" && chmod +x "$t/header" && header=$t/header
all=("${environment[@]}")
inside /usr/bin/env -0 >"$t/out"; same 'all kinds of variables' "$t/out"
[[ ! -e $t/env ]] || complain '--inside: the file with the environment stays behind'
environment=("${all[@]}" "${many[@]}")
inside /usr/bin/env -0 >"$t/out"; same 'very many variables' "$t/out"
# every variable bash treats in its own way, one at a time and with values it would not take
for n in $(env -i /bin/bash --norc -ic 'compgen -v' 2>/dev/null) MAILCHECK COPROC READLINE_LINE READLINE_POINT histchars auto_resume PROMPT_COMMAND \
    FIGNORE IGNOREEOF COMP_CWORD COMP_KEY COMP_LINE COMP_POINT COMP_TYPE COMP_WORDBREAKS COMP_WORDS OPTERR TEXTDOMAIN HISTSIZE HISTFILESIZE \
    HISTTIMEFORMAT HISTIGNORE HISTCONTROL CHILD_MAX EXECIGNORE FUNCNEST EPOCHREALTIME BASH_XTRACEFD BASH_COMPAT BASH_ARGV0 GLOBSORT TIMEFORMAT LANGUAGE; do
    for v in xyz ''; do
        environment=("$n=$v")
        inside /usr/bin/env -0 >"$t/out" 2>"$t/err"; same "$n='$v'" "$t/out"
        [[ ! -s $t/err ]] || complain "--inside: $n='$v': $(<"$t/err")"
    done
done
environment=(A=1)
inside /usr/bin/env -0 >"$t/out"; same 'nothing that was not there' "$t/out"

# a command with = in its path or name is a command, not one more variable
mkdir "$t/bin=1"
# not a copy of env: where all coreutils are one program, it goes by its name. Nor a shell script: it would change them
cat >"$t/bin=1/a=b" <<'EOF'
#!/usr/bin/python3
import sys
sys.stdout.buffer.write(open("/proc/self/environ", "rb").read())
EOF
chmod +x "$t/bin=1/a=b"
environment=("${all[@]}")
inside "$t/bin=1/a=b" -0 >"$t/out"; same 'a command with = in its path' "$t/out"
environment=("PATH=$t/bin=1:/usr/bin:/bin" A=1)
inside a=b -0 >"$t/out" 2>/dev/null; same 'a command with = in its name, from PATH' "$t/out"
[[ ! -e $t/ran ]] || complain '--inside: BASH_ENV of the caller was run'

environment=(A=1 PATH=/usr/bin:/bin)
is '--inside: the umask' 0027 "$(inside /bin/sh -c umask)"
is '--inside: the arguments' "<a b><><*><x=y><a${nl}b>" "$(inside /usr/bin/printf '<%s>' 'a b' '' '*' x=y "a${nl}b")"
inside /bin/sh -c 'exit 42'; is '--inside: the exit status' 42 "$?"

# what is in the arguments everybody can see: only names bash cannot hold, or that mean something to it
printf '#!/bin/bash -p\nprintf "%%s\\n" "$@" >"%s/seen"\n' "$t" >"$t/fake-env"; chmod +x "$t/fake-env"
sed "s|exec /usr/bin/env |exec $t/fake-env |" src/client/00-header.sh >"$t/header"
environment=(TOKEN=SECRET1 api_key=SECRET2 $'Multi=x\nSECRET3' AWS_SECRET=SECRET4 LANG=visible
    # like the names that mean something to bash, but others
    OPTIONS_TOKEN=SECRET5 FUNCTION_KEY=SECRET6 COMP_API_KEY=SECRET7 EPOCH_KEY=SECRET8 BASHLY_TOKEN=SECRET9)
inside /bin/true
[[ -e $t/seen ]] || complain '--inside: the test does not see the arguments of env'
has '--inside: the arguments of env' 'LANG=visible /bin/true' "$(xargs <"$t/seen")"
! grep -q SECRET "$t/seen" || complain "--inside: secrets in the arguments: $(xargs <"$t/seen")"

# --- Firefox profiles ---
while IFS='|' read -r args want; do
    read -ra a <<<"$args"
    is "ff_profile_arg $args" "$want" "$(ff_profile_arg "${a[@]}")"
done <<'LIST'
|
https://x.example --new-window|
-P work|name work
-p work|name work
--P work https://x|name work
-P|other
-P --no-remote|other
-profile /tmp/p|path /tmp/p
--profile /tmp/p|path /tmp/p
--profile=/tmp/p=1|path /tmp/p=1
-profile|other
-ProfileManager|other
--profilemanager|other
--no-remote -P work|name work
LIST
is 'ff_profile_arg: a name with a space' 'name my work' "$(ff_profile_arg -P 'my work')"

profiles() {    # profiles NAME WANTED – in the profiles.ini below, by HOME
    is "ff_profile_dir '$1'" "$2" "$(HOME=$t/home XDG_CONFIG_HOME=${xdg:-} ff_profile_dir "$1")"
}
profiles nslanes ''    # no Firefox at all
mkdir -p "$t/home/.mozilla/firefox" "$t/xdg/mozilla/firefox"
cat >"$t/home/.mozilla/firefox/profiles.ini" <<'INI'
[Install4F96D1932A9F858E]
Default=abc.default
[Profile1]
Name=nslanes
IsRelative=1
Path=abc.nslanes
[Profile0]
Path=/data/ff=x
Name=my work
IsRelative=0
[Profile2]
Name=nslanes
Path=second
[General]
StartWithLastProfile=1
[Profile3]
Name=last
Path=xyz.last
INI
profiles nslanes "$t/home/.mozilla/firefox/abc.nslanes"
profiles 'my work' '/data/ff=x'
profiles last "$t/home/.mozilla/firefox/xyz.last"
profiles nslane ''
profiles '' ''
printf '[Profile0]\nName=nslanes\nIsRelative=1\nPath=new\n' >"$t/xdg/mozilla/firefox/profiles.ini"
xdg=$t/xdg profiles nslanes "$t/xdg/mozilla/firefox/new"

# ff_prepare – which profile Firefox gets, and that it does not run already. A profile in use has a lock (a link to
# "IP:+PID") and is among the files the process has open
eval "$(declare -f ff_guard | sed "s|/proc/|$t/ffproc/|g")"
p=$t/home/.mozilla/firefox/abc.nslanes; mkdir -p "$p" "$t/other profile"
runs() {    # runs PROFILE-DIRECTORY TUNNEL [FAMILY] – Firefox runs with it, in that tunnel, "outside", or "unknown"
    rm -rf "${t:?}/ffproc"; ln -sfn '127.0.0.1:+4242' "$1/lock"; runs_in=$2
    mkdir -p "$t/ffproc/4242/fd"; ln -s "$1/places.sqlite" "$t/ffproc/4242/fd/7"
    printf 'A=1\0%s' "${3:+NSLANES_IP=$3}" >"$t/ffproc/4242/environ"
}
prepare() {    # prepare ARGUMENTS… – sets rc and out: what is added to the arguments, or the error
    out=$(
        tunnel=warp family=${want_family:-} HOME=$t/home; unset XDG_CONFIG_HOME DISPLAY WAYLAND_DISPLAY; set -e
        ip() { case $runs_in in outside) ;; unknown) return 1 ;; *) echo "$runs_in" ;; esac; }
        firefox() {
            echo "created $*" >>"$t/created"
            [[ -z ${broken:-} ]] || return "$broken"
            printf '[Profile9]\nName=%s\nIsRelative=1\nPath=made\n' "$2" >>"$HOME/.mozilla/firefox/profiles.ini"
            mkdir -p "$HOME/.mozilla/firefox/made"
        }
        ff_prepare "$@" 2>&1; echo "${ff_add[*]}"
    ); rc=$?
}
runs_in=outside
prepare; is 'Firefox: the profile of nslanes' '0|-P nslanes' "$rc|$out"
prepare https://x.example; is 'Firefox: … once in user.js' 1 "$(grep -c disable-workspace-management "$p/user.js")"
prepare -P 'my work'; is 'Firefox: a profile of your own' '0|' "$rc|$out"
prepare -ProfileManager; is 'Firefox: the profile manager' '0|' "$rc|$out"
prepare --profile "$t/none"; is 'Firefox: a directory that is not there' '0|' "$rc|$out"
ln -s 127.0.0.1:+4242 "$p/lock"; prepare; [[ $rc == 0 && ! -L $p/lock ]] || complain "Firefox: a lock left over from a crash: $rc $out"
runs "$p" nord; prepare; is 'Firefox runs in another tunnel: status' 1 "$rc"; has 'Firefox runs in another tunnel' 'already runs in the tunnel nord' "$out"
[[ -L $p/lock ]] || complain 'Firefox runs: its lock was removed'
runs "$p" outside; prepare; has 'Firefox runs outside' 'already runs outside any tunnel' "$out"
runs "$p" unknown; prepare; has 'Firefox runs somewhere' 'already runs (PID 4242)' "$out"
runs "$p" warp; prepare; is 'Firefox runs in this tunnel: a new window' '0|-P nslanes' "$rc|$out"
want_family=4; prepare; is 'Firefox runs with both families, -4 is asked for: status' 1 "$rc"
has 'Firefox runs with both families' 'with both IPv4 and IPv6. A new window would open in it, with IPv4 only would not apply' "$out"
runs "$p" warp 4; prepare; is 'Firefox runs with -4 too' 0 "$rc"
want_family=''; prepare; is 'Firefox runs with -4, both are asked for' 1 "$rc"
runs "$t/other profile" nord; ln -s "$t/other profile" "$t/link"
prepare --profile "$t/link"; has 'Firefox: a directory by a link' 'already runs in the tunnel nord' "$out"
ff_profile=mine; prepare; is 'Firefox: NSLANES_FIREFOX_PROFILE that is not there' '1|nslanes: the Firefox profile "mine" (NSLANES_FIREFOX_PROFILE) does not exist' "$rc|$out"
[[ ! -e $t/created ]] || complain 'Firefox: a profile was made for another name'
ff_profile=last; prepare; is 'Firefox: NSLANES_FIREFOX_PROFILE' '0|-P last' "$rc|$out"
[[ ! -e $t/home/.mozilla/firefox/xyz.last/user.js ]] || complain 'Firefox: user.js in a profile that is not ours'
ff_profile=nslanes; printf '[Profile0]\nName=x\nPath=x\n' >"$t/home/.mozilla/firefox/profiles.ini"
broken=1; prepare; is 'Firefox: no profile can be made: status' 1 "$rc"; has 'Firefox: no profile can be made' 'cannot create' "$out"
broken=0; prepare; is 'Firefox: it says that it made one: status' 1 "$rc"; has 'Firefox: it says that it made one' 'is not there after creating it' "$out"
broken=''; prepare
is 'Firefox: the profile is made the first time' "0|nslanes: creating the Firefox profile \"nslanes\"${nl}-P nslanes" "$rc|$out"
[[ -s $t/home/.mozilla/firefox/made/user.js ]] || complain 'Firefox: the new profile has no user.js'

# --- texts ---
texts() {    # texts DOTS UTF-8-TEXT WANTED-PLAIN – in this locale
    local w s l
    for w in '5 abc|abc  ' '3 abc|abc' '0 abc|' "4 abcdefgh|$1" '3 |   '; do
        s=${w%%|*}; fit "${s%% *}" "${s#* }"
        is "fit $s ($LC_ALL)" "${w#*|}" "$fitted"
    done
    to_plain "$2"; is "to_plain ($LC_ALL)" "$3" "$plain"
    to_plain $'a\e[2J\tb\n\x7f'; is "to_plain: control characters ($LC_ALL)" 'a?[2J?b??' "$plain"
}
texts 'abc…' 'a – b · c … ↑↓ → ž' 'a – b · c … ↑↓ → ž'
fit 4 'žluťoučký'; is 'fit counts characters' 'žlu…' "$fitted"
( LC_ALL=C; bad=0; . src/client/10-text.sh; texts 'a...' 'a – b · c … ↑↓ ←' 'a - b - c ... up/down left'; exit "$bad" ) || bad=1
folds() { fold "$2" "$3"; is "fold: $1" "$4" "$(IFS='|'; echo "${lines[*]}")"; }
folds 'short'               10 'abc'                 'abc'
folds 'nothing'             10 ''                    ''
folds 'exactly the width'   5  'ab cd'               'ab cd'
folds 'at a space'          10 'one two three four'  'one two|three four'
folds 'a space just after'  3  'one two'             'one|two'
folds 'a long word'         4  'abcdefghij'          'abcd|efgh|ij'
folds 'a space too early'   8  'a bcdefghijkl'       'a bcdefg|hijkl'

# --- the health of a tunnel ---
run_dir=$t/run conf_dir=$t/conf
mkdir -p "$run_dir"/{health,held,paused} "$conf_dir"
unset EPOCHSECONDS; EPOCHSECONDS=1000    # from now on an ordinary variable
health_file() { printf '%s\n' "${@:3}" >"$run_dir/health/$1"; touch -d "@$2" "$run_dir/health/$1"; }    # health_file TUNNEL TIME LINE…
healthy() { load_health x; is "load_health: $1" "$2" "$health|$health_detail|$health_endpoint"; }
load_health none; is 'load_health: no file' unknown "$health"; has 'load_health: no file' 'stop and start it' "$health_detail"
health_file x 910 state=ok since=1 detail=works endpoint=1.2.3.4:5; healthy 'written 90 s ago' 'ok|works|1.2.3.4:5'
health_file x 909 state=ok detail=works endpoint=1.2.3.4:5
load_health x; is 'load_health: written 91 s ago' 'unknown|' "$health|$health_endpoint"; has 'load_health: written 91 s ago' 'nothing watches' "$health_detail"
health_file x 1000 state=ok 'detail=handshake 5 s ago' handshake=950;  healthy 'the age as it is now' 'ok|handshake 50 s ago|'
health_file x 1000 state=ok 'detail=peer 1 of 2, a: handshake 1 min ago' handshake=700; healthy 'the age of one peer' 'ok|peer 1 of 2, a: handshake 5 min ago|'
health_file x 1000 state=stale 'detail=no answer from the server for 6 min' handshake=600; healthy 'a problem as it was written' 'stale|no answer from the server for 6 min|'
health_file x 1000 'state=$(x)' 'detail=a=b;c' 'PATH=/evil';           healthy 'never run' '$(x)|a=b;c|'

# --- STATE ---
word() {    # word TYPE UNIT HEALTH WORD LEVEL DETAIL
    types=([x]=$1) st_unit=([x]=$2)
    health_file x 1000 "state=$3" $'detail=the \e detail' endpoint=1.2.3.4:5
    load_word x
    is "load_word: $1 $2 $3" "$4|$5|$6" "${st_word[x]}|${st_level[x]}|${st_detail[x]}"
}
while IFS='|' read -r h want; do word wg active "$h" "$want" warn 'the ? detail · server 1.2.3.4:5'; done <<'LIST'
starting|starting
stale|no reply
offline|offline
connecting|connecting
nolease|no lease
nocable|no cable
LIST
word wg   active       ok      up       good 'the ? detail · server 1.2.3.4:5'
word ovpn active       unknown up       good 'the ? detail · server 1.2.3.4:5'
word link activating   ok      starting warn ''
word wg   deactivating ok      stopping warn ''
word wg   inactive     ok      down     off  ''
printf 'wrong\e password' >"$run_dir/health/x.failed"
word wg   failed       ok      failed   bad  'wrong? password'
rm "$run_dir/health/x.failed"
types=([x]=wg) st_unit=([x]=failed); load_word x; has 'load_word: failed, nobody knows why' 'journalctl -u nslanes@x' "${st_detail[x]}"
types=([x]=conflict) st_unit=([x]=inactive); load_word x; is 'load_word: several files' '2 files|bad' "${st_word[x]}|${st_level[x]}"

# --- the programs in the tunnels, from a /proc of our own ---
eval "$(declare -f load_programs load_proxy proxy_port | sed "s|/proc/|$t/proc/|g; s|/run/netns/|$t/netns/|g; s|/etc/systemd/system/|$t/units/|g")"
mkdir -p "$t/proc" "$t/netns" "$t/units"
for n in warp lab other; do : >"$t/netns/$n"; done
process() {    # process PID PARENT NAMESPACE NAME
    mkdir -p "$t/proc/$1/ns"
    printf '%s (%s) S %s 1 1\n' "$1" "$4" "$2" >"$t/proc/$1/stat"
    printf '%s\n' "$4" >"$t/proc/$1/comm"
    ln -s "net:[$(stat -c %i "$t/netns/$3" 2>/dev/null || echo 1)]" "$t/proc/$1/ns/net"
}
process 10 1  main  systemd
process 20 10 warp  firefox
process 21 20 warp  'Web Content'
process 22 21 warp  'Web Content'
process 30 10 lab   $'a\e[2J) S 20'
process 40 10 other hidden
tunnels=(warp lab down) types=([warp]=wg [lab]=link [down]=wg) st_progs=()
load_programs
is 'load_programs: without the children' firefox "${st_progs[warp]:-}"
is 'load_programs: a strange name'       'a?[2J) S 20' "${st_progs[lab]:-}"
is 'load_programs: nothing in it, not a tunnel' '|' "${st_progs[down]:-}|${st_progs[other]:-}"
process 23 10 warp curl; process 24 10 warp curl; process 25 10 warp firefox-bin
st_progs=(); load_programs
is 'load_programs: each name once' 'curl firefox firefox-bin' "$(tr -d ' ' <<<"${st_progs[warp]}" | tr , '\n' | sort | xargs)"

# --- everything together: what the helper lists, the units, the overview ---
check_helper() { :; }
h() { printf '%s\n' 'lab link share' 'ov ovpn' 'two conflict' 'usb link' 'warp wg' "! Bad Name.conf"; }
load_tunnels
is 'load_tunnels: VPN tunnels first' 'ov two warp lab usb' "${tunnels[*]}"
is 'load_tunnels: types' 'ovpn conflict wg link' "${types[ov]} ${types[two]} ${types[warp]} ${types[lab]}"
is 'load_tunnels: shared ports' '1|' "${shared[lab]:-}|${shared[usb]:-}"
is 'load_tunnels: unused files' 'Bad Name.conf' "${unused[*]}"

unit() { printf '%s\n' "Id=$1" "ActiveState=$2" "UnitFileState=$3" ''; }
systemctl() {
    if [[ $* == *MainPID* ]]; then echo "${proxy_pid:-50}"; return; fi
    # a unit that is not loaded still has a block; the order of the lines is not fixed
    unit nslanes@warp.service active enabled;           unit nslanes-proxy@warp.socket active enabled; unit nslanes-proxy@warp.service active static
    printf '%s\n' UnitFileState=disabled ActiveState=active Id=nslanes@ov.service ''
    unit nslanes-proxy@ov.socket active disabled
    unit nslanes@lab.service active disabled;           unit nslanes-proxy@lab.socket active enabled;  unit nslanes-proxy@lab.service inactive static
    unit nslanes@usb.service failed disabled;           unit nslanes-proxy@usb.socket failed enabled
}
for n in warp:1081 lab:1082 usb:1083 ov:1084; do
    mkdir "$t/units/nslanes-proxy@${n%:*}.socket.d"
    printf '# port\n[Socket]\nListenStream=127.0.0.1:%s\n' "${n#*:}" >"$t/units/nslanes-proxy@${n%:*}.socket.d/port.conf"
done
: >"$run_dir/held/lab"; : >"$run_dir/held/usb"
health_file warp 1000 state=stale detail=x; health_file ov 1000 state=ok detail=x; health_file lab 1000 state=ok detail=x
mkdir "$t/proc/50"; printf 'systemd-socket-proxyd\0127.0.0.1:1080\0' >"$t/proc/50/cmdline"
states() { local x; load_state; for x in "${tunnels[@]}"; do printf '%s:%s:%s:%s%s\n' "$x" "${st_word[$x]}" "${st_mode[$x]}" "${st_port[$x]:-}" "${st_proxy[$x]:+ ${st_proxy[$x]}}"; done; }
is 'load_state' "ov:up:on demand:${nl}two:2 files:on demand:${nl}warp:no reply:permanent:1081 in use${nl}lab:up:by hand:1082 listening${nl}usb:failed:on demand:1083 failed" "$(states)"
printf 'systemd-socket-proxyd\0/run/nslanes/no-tunnel.sock\0' >"$t/proc/50/cmdline"; : >"$run_dir/paused/lab"
has 'load_state: a proxy that only closes connections' '1081 no tunnel' "$(states)"
has 'load_state: a paused proxy' '1082 paused' "$(states)"

table=$(overview 2>"$t/err")
is 'overview' "TUNNEL  TYPE  STATE     MODE       PROXY            PROGRAMS
ov      ovpn  up        on demand  —                —
two     ?     2 files   on demand  —                —
lab     port  up        by hand    :1082 paused     a?[2J) S 20
usb     port  failed    on demand  :1083 failed     —" "$(grep -v '^warp' <<<"$table")"
has 'overview: the programs' 'permanent  :1081 no tunnel  ' "$(grep '^warp' <<<"$table")"
has 'overview: a file that is not used, as an error' 'Bad Name.conf is not used' "$(<"$t/err")"
h() { :; }
is 'overview without tunnels' '' "$(overview 2>"$t/err" | sed 's/ *$//')"
has 'overview without tunnels: what to do' 'there are no tunnels yet' "$(<"$t/err")"
h() { return 1; }
out=$(load_tunnels 2>&1); is 'load_tunnels: the helper fails' "1 nslanes: the list of the tunnels cannot be read" "$? $out"

# --- errors ---
# errors NAME STATUS SETUP COMMAND… – without any terminal; sets out (standard error) and notified
errors() {
    : >"$t/notified"
    (
        notify-send() { printf '%s\n' "${*: -1}" >>"$t/notified"; }
        menu_suspend() { echo "[menu off]" >&2; }
        unset DISPLAY WAYLAND_DISPLAY NSLANES_ERRFILE
        eval "$3"; "${@:4}"
    ) </dev/null >/dev/null 2>"$t/err"
    is "$1: status" "$2" "$?"
    out=$(<"$t/err") notified=$(<"$t/notified")
}
errors 'die' 1 '' die 'it is' broken;                        is 'die: the message' 'nslanes: it is broken' "$out"
is 'die: no display, no notification' '' "$notified"
errors 'die_with' 127 '' die_with 127 'not found';           is 'die_with: the message' 'nslanes: not found' "$out"
errors 'die' 1 '' die $'a\e[2J\nb';                          is 'die: no control characters' 'nslanes: a?[2J?b' "$out"
errors 'die in the menu' 1 in_menu=1 die x;                  is 'die: the menu ends first' "[menu off]${nl}nslanes: x" "$out"
errors 'die for a launcher' 1 DISPLAY=:0 die broken;         is 'die for a launcher: a notification' broken "$notified"
errors 'a notification' 1 DISPLAY=:0 die 'a <b>server</b>'; is 'a notification: no markup' 'a ‹b>server‹/b>' "$notified"
errors 'die on Wayland' 1 WAYLAND_DISPLAY=w die broken;      is 'die on Wayland: a notification' broken "$notified"
: >"$t/errfile"
errors 'die for the menu' 1 "DISPLAY=:0 NSLANES_ERRFILE=$t/errfile" die broken
is 'die for the menu: in its file, no notification' 'broken|' "$(<"$t/errfile")|$notified"
errors 'the file of the menu is gone' 1 "DISPLAY=:0 NSLANES_ERRFILE=$t/gone" die broken
[[ -z $notified && ! -e $t/gone ]] || complain 'die for the menu: makes its file again, or notifies'
errors 'no notification service' 1 'DISPLAY=:0; notify-send() { return 1; }' die broken; is 'no notification service' 'nslanes: broken' "$out"
# one terminal is enough: the message is seen there
is 'with a terminal: no notification' '' "$(DISPLAY=:0 script -qec "bash -c '
    . src/client/00-header.sh; notify-send() { echo notified; }; notify x 2>/dev/null </dev/null'" /dev/null </dev/null)"

# --- the menu notices every change of the configurations, also a second one within the same second ---
conf_dir=$t/changes; mkdir "$conf_dir"
while (( 10#${EPOCHREALTIME#*[.,]} > 500000 )); do sleep 0.05; done    # not over the end of the second
: >"$conf_dir/a.conf"; before=$(tunnels_changed); sleep 0.1; : >"$conf_dir/b.conf"
[[ $(tunnels_changed) != "$before" ]] || complain 'a second new configuration within one second is not noticed'

(( bad )) || echo "client ok"
exit "$bad"
