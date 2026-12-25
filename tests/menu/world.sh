# shellcheck shell=bash
# world.sh – sourced by tests/menu/monkey.sh and tests/completions/tab.sh: nslanes put together from src/client with a
# stand-in helper, sudo, systemctl and ip, all in the directory $T. Nothing outside of it is read or changed; no root,
# no tunnels. A tunnel here is a file in $T/tunnels, "up" is a word in $T/active, a program is a sleeping script.
# The caller sets T; world PATH_TO_REPO makes it; $T/bin/nslanes is the program, $T/calls what the helper was asked for.

stand_in() { { printf '#!/bin/bash\nT=%q\n' "$T"; cat; } >"$T/bin/$1"; chmod +x "$T/bin/$1"; }
# tunnel NAME TYPE – wg, ovpn or link; add it (or take it away: rm "$T/tunnels/NAME.TYPE")
tunnel() { : >"$T/tunnels/$1.$2"; }

world() {
    local repo=$1
    mkdir -p "$T"/{bin,tunnels,active,enabled,progs,netns,home,run/health,run/held,run/paused,units}
    : >"$T/calls"
    cat "$repo"/src/client/*.sh | sed -e 's|@VERSION@|0.0.0-test|g' -e "s|@LIBEXECDIR@|$T/bin|g" \
        -e "s|/etc/nslanes/tunnels|$T/tunnels|g" -e "s|^run_dir=.*|run_dir=$T/run|" -e "s|/run/netns/|$T/netns/|g" \
        -e "s|/etc/systemd/system/nslanes-proxy@|$T/units/nslanes-proxy@|g" >"$T/bin/nslanes"
    chmod +x "$T/bin/nslanes"

    stand_in sudo <<'S'
[[ ! -e $T/no-sudo ]] || exit 1
[[ $1 != -n ]] || shift
exec "$@"
S
    stand_in notify-send <<<'exit 0'
    # what it does to a tunnel depends on its name: bad does not start, slow takes its time until Ctrl+C
    stand_in nslanes-helper <<'S'
cmd=$1 t=${2:-} only=
[[ $cmd != run || $t != -[46] ]] || { only=$t t=$3; shift; }
[[ $cmd == @(--version|list|selftest) ]] || echo "${only:+only $only }$*" >>"$T/calls"
there() { compgen -G "$T/tunnels/$t.*" >/dev/null || { echo "nslanes: unknown tunnel '$t'" >&2; exit 125; }; }
up() {
    there
    [[ $t != bad* ]] || { echo "the server did not answer in time" >"$T/run/health/$t.failed"; echo failed >"$T/active/$t"
                          echo "nslanes: $t: the server did not answer in time" >&2; exit 1; }
    if [[ $t == slow* && ! -e $T/active/$t ]]; then
        echo activating >"$T/active/$t"
        trap 'rm -f "$T/active/$t"; exit 1' INT TERM HUP
        for (( i = 0; i < 15; i++ )); do sleep 0.1; done
        trap - INT TERM HUP
    fi
    echo active >"$T/active/$t"; : >"$T/netns/$t"; rm -f "$T/run/paused/$t" "$T/run/health/$t.failed"
    printf 'state=ok\ndetail=handshake 1 s ago\nendpoint=192.0.2.1:51820\nhandshake=%s\n' "$EPOCHSECONDS" >"$T/run/health/$t"
}
case $cmd in
    --version) if [[ -e $T/old-helper ]]; then echo "nslanes 0.0.0-old api 3"; else echo "nslanes 0.0.0-test api 4"; fi ;;
    selftest)  if [[ -e $T/no-ipv6 ]]; then printf -- '-4: ok\n-6: the kernel has no IPv6\n'; else printf -- '-4: ok\n-6: ok\n'; fi ;;
    list)      for f in "$T"/tunnels/*.*; do
                   [[ -e $f ]] || continue
                   n=${f##*/}; n=${n%.*}; share=; [[ ! -e $T/shared.$n ]] || share=share
                   files=("$T/tunnels/$n".*) type=${f##*.}; (( ${#files[@]} == 1 )) || type=conflict
                   if [[ ! $n =~ ^[a-z0-9-]{1,12}$ ]]; then echo "! ${f##*/}"; else echo "$n $type $share"; fi
               done | sed 's/ conf / wg /' | uniq ;;
    start)     up; : >"$T/run/held/$t" ;;
    stop)      # the client must have ended the programs first
               while read -r p; do [[ ! -e /proc/$p ]] || echo "STOPPED UNDER $p" >>"$T/calls"; done < <(cat "$T/progs/$t" 2>/dev/null)
               [[ ! -e $T/units/nslanes-proxy@$t.socket.d/port.conf ]] || : >"$T/run/paused/$t"
               rm -f "$T/active/$t" "$T/run/held/$t" "$T/netns/$t" "$T/run/health/$t" "$T/run/health/$t.failed" ;;
    enable)    up; : >"$T/enabled/$t" ;;
    disable)   rm -f "$T/enabled/$t"; [[ ! -e $T/active/$t ]] || : >"$T/run/held/$t" ;;
    proxy-on)  there; mkdir -p "$T/units/nslanes-proxy@$t.socket.d"
               echo 'ListenStream=127.0.0.1:1081' >"$T/units/nslanes-proxy@$t.socket.d/port.conf" ;;
    proxy-off) rm -rf "$T/units/nslanes-proxy@$t.socket.d" "$T/run/paused/$t" ;;
    port)      if [[ $3 == share ]]; then : >"$T/shared.$t"; else rm -f "$T/shared.$t"; fi; echo "$t: $3" ;;
    run)       up; shift 2; exec "$@" ;;
    *)         echo "nslanes: the stand-in does not know $cmd" >&2; exit 125 ;;
esac
S
    stand_in systemctl <<'S'
if [[ $1 == show && $2 == -P ]]; then echo 0; exit; fi
u=${*: -1} t=${u#*@}; t=${t%.*}
case "$*" in
    *is-active*nslanes@*)  grep -qx active "$T/active/$t" 2>/dev/null; exit ;;
    *is-enabled*nslanes@*) [[ -e $T/enabled/$t ]]; exit ;;
esac
[[ $1 == show ]] || exit 1
for u; do
    [[ $u == nslanes* ]] || continue
    t=${u#*@}; t=${t%.*} active=inactive file=disabled
    case $u in
        nslanes@*)      { read -r active <"$T/active/$t"; } 2>/dev/null; [[ ! -e $T/enabled/$t ]] || file=enabled ;;
        *.socket)       active=active file=enabled ;;
        *)              file=static ;;
    esac
    printf 'Id=%s\nActiveState=%s\nUnitFileState=%s\n\n' "$u" "$active" "$file"
done
S
    stand_in ip <<'S'
[[ "$1 $2" == 'netns pids' ]] || exit 0
while read -r p; do [[ ! -e /proc/$p ]] || echo "$p"; done < <(cat "$T/progs/$3" 2>/dev/null)
S
    # load_programs asks find for the namespaces of all processes: here those of the programs below, others as they are
    stand_in find <<'S'
[[ $1 == /proc/* && " $* " == *" /proc/"*"/ns/net "* ]] || exec /usr/bin/find "$@"
for f in "$T"/progs/*; do
    [[ -e $f && -e $T/netns/${f##*/} ]] || continue
    i=$(stat -c %i "$T/netns/${f##*/}")
    while read -r p; do [[ ! -e /proc/$p ]] || echo "net:[$i] /proc/$p/ns/net"; done <"$f"
done
S
    # firefox: runs in its tunnel until TERM, and says how it ended
    stand_in firefox <<'S'
if [[ $1 == -CreateProfile ]]; then
    mkdir -p "$HOME/.mozilla/firefox/p"; printf '[Profile0]\nName=%s\nIsRelative=1\nPath=p\n' "$2" >"$HOME/.mozilla/firefox/profiles.ini"
    exit
fi
echo $$ >>"$T/progs/$NSLANES_TUNNEL"
trap 'echo "ENDED $NSLANES_TUNNEL" >>"$T/calls"; exit 0' TERM
while [[ -d $T/progs ]]; do sleep 0.2; done
S
    # the shell: keys typed at it must not be run as commands
    stand_in shell <<'S'
stty -isig 2>/dev/null; sleep 0.3
S
}
# nslanes_env COMMAND… – in the environment of this world
nslanes_env() {
    env -i HOME="$T/home" USER="${USER:-tester}" SHELL="$T/bin/shell" PATH="$T/bin:/usr/bin:/bin" TERM=screen-256color \
        LC_ALL="${NSLANES_TEST_LOCALE:-C.UTF-8}" DISPLAY=:99 XDG_RUNTIME_DIR="$T/home" "$@"
}
