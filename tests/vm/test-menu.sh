#!/bin/bash
# nslanes VM test of the menu in a real terminal: tmux as the test user, keys with send-keys, screens with capture-pane.
# shellcheck disable=SC1091    # /etc/os-release of the VM
exec > >(exec cat >/dev/ttyS1) 2>&1
echo "=== NSLANES-TEST START $(. /etc/os-release; echo "$PRETTY_NAME") $(uname -r)"
mkdir -p /root/src && tar xf /root/nslanes.tar -C /root/src || exit 1
. /root/src/tests/vm/lib.sh || exit 1
selinux_info
H=/usr/local/libexec/nslanes-helper
pkgs wireguard-tools openvpn microsocks nftables make sudo openssh-server tmux
add_tester
cd /root/src || exit 1
expect 'make install' 'installed nslanes 0.0.0-vmtest.*rc=0' -- make -s install VERSION=0.0.0-vmtest
usermod -aG nslanes tester
wg_server srv 51820 10.99.0
wg_tunnel test srv 127.0.0.1:51820 10.99.0.2
wg_tunnel wrong srv 127.0.0.1:51820 10.99.0.3
sed -i "s|^PublicKey = .*|PublicKey = $(wg genkey | wg pubkey)|" /etc/nslanes/tunnels/wrong.conf
printf 'client\nremote 127.0.0.1 1999 tcp-client\nconnect-retry-max 1\n<ca>\n</ca>\n' >/etc/nslanes/tunnels/nowhere.ovpn
printf 'MAC=02:00:00:00:00:99\nADDRESS=10.9.0.1/24\n' >/etc/nslanes/tunnels/absent.link
chmod 600 /etc/nslanes/tunnels/*
r "$H" enable wrong
r "$H" start nowhere
r "$H" start absent
sleep 22

# the tester's own shell in tmux, so that the terminal can be looked at after nslanes has ended
su_tmux() { setpriv --reuid=tester --regid=tester --init-groups env -i HOME=/home/tester USER=tester SHELL=/bin/bash \
    PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 TERM=xterm-256color XDG_RUNTIME_DIR= tmux -u "$@"; }
T "LANG=C.UTF-8 tmux -u new-session -d -s m -x 100 -y 30 bash"
tm() { su_tmux "$@"; }
key() { tm send-keys -t m "$@"; sleep "${pause:-1}"; }
shows() { tm capture-pane -p -t m | grep -qE -- "$1"; }
# sees NAME PATTERN [SECONDS] – the screen shows it in time (the menu refreshes every 2 s)
sees() {
    wait_for "${3:-8}" shows "$2" >/dev/null
    if shows "$2"; then verdict PASS "$1"; else verdict FAIL "$1" "expected $2"; tm capture-pane -p -t m; fi
}
key nslanes Enter
sees 'the menu' 'TUNNEL +TYPE +STATE +MODE +PROXY +PROGRAMS'
r tm capture-pane -p -t m
sees 'a wrong key' 'wrong +wg +no reply +permanent'
sees 'a server that is not there' 'nowhere +ovpn +failed'
sees 'a port that is not there' 'absent +link +failed'
sees 'network ports are last' '4 +absent'
expect 'colours' '38;5;14mtest.*38;5;13mabsent' -- tm capture-pane -p -e -t m
# test is the second one: nowhere, test, wrong, absent
key Down
sees 'arrow down' '❯ 2 +test'
key 2
sees 'a number' '❯ 2 +test'
tm send-keys -t m -H 1b; sleep 0.15; tm send-keys -t m -H 5b 42; sleep 1
sees 'an arrow in two pieces' '❯ 3 +wrong'
key 2
key Enter
sees 'the actions' 'start +bring it up'
key Escape
sees 'Esc goes back' 'TUNNEL +TYPE'
key Enter; key 1
sees 'start' '✔ test is up'
key Enter
sees 'permanent offered' 'permanent +permanent: up now'
n=$(tm capture-pane -p -t m | sed -nE 's/^.? *([0-9]) +permanent .*/\1/p'); key "$n"
sees 'permanent' 'test +wg +up +permanent'
key Enter; sees 'health in the menu of the tunnel' 'health: handshake .* endpoint 127\.0\.0\.1:51820' 12
n=$(tm capture-pane -p -t m | sed -nE 's/^.? *([0-9]) +proxy-on .*/\1/p'); key "$n"
sees 'proxy-on' 'test +wg +up +permanent +:1081'
T 'setsid nslanes test sleep 300 >/dev/null 2>&1 </dev/null & sleep 2'
sees 'the program' 'test .*sleep'
key Enter
sees 'stop+end offered' 'stop\+end'
n=$(tm capture-pane -p -t m | sed -nE 's/^.? *([0-9]) +shell .*/\1/p'); pause=3 key "$n"
sees 'a shell in the tunnel' 'Shell in the tunnel test'
# shellcheck disable=SC2016    # expanded by the shell in the tunnel
key 'echo in=$NSLANES_TUNNEL' Enter
sees 'really in it' '^in=test'
key exit Enter
sees 'back in the menu' 'TUNNEL +TYPE'
key Enter
n=$(tm capture-pane -p -t m | sed -nE 's/^.? *([0-9]) +stop\+end .*/\1/p'); pause=3 key "$n"
sees 'stop+end' 'programs in test ended, test is down' 12
expect 'the program has ended' 'rc=1' -- pgrep -x -u tester sleep
key Enter
n=$(tm capture-pane -p -t m | sed -nE 's/^.? *([0-9]) +on-demand .*/\1/p'); key "$n"
sees 'on demand' 'test +wg +down +on demand'
tm resize-window -t m -x 70; sleep 5
r tm capture-pane -p -t m
check 'a narrower window: one line per tunnel' test "$(tm capture-pane -p -t m | grep -cE '^.? *[0-9] +(nowhere|test|wrong|absent) ')" = 4
check 'and one heading' test "$(tm capture-pane -p -t m | grep -c TUNNEL)" = 1
key q
key 'stty -a | tr " ;" "\n\n" | grep -xE -- "-?(echo|icanon)" | xargs echo tty:' Enter
sees 'q restores the terminal' 'tty: icanon echo'
expect 'the cursor is visible' '^1' -- tm display-message -p -t m '#{cursor_flag}'
failed_units nslanes@nowhere.service nslanes@absent.service
denials
end_test
