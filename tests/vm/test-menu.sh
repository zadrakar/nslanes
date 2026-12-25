#!/bin/bash
# nslanes VM test of the menu in a real terminal: tmux as the test user, keys with send-keys, screens with capture-pane.
# shellcheck disable=SC1091    # /etc/os-release of the VM
exec > >(exec cat >/dev/ttyS1) 2>&1
echo "=== NSLANES-TEST START $(. /etc/os-release; echo "$PRETTY_NAME") $(uname -r)"
mkdir -p /root/src && tar xf /root/nslanes.tar -C /root/src || exit 1
. /root/src/tests/vm/lib.sh || exit 1
selinux_info
H=/usr/local/libexec/nslanes-helper
pkgs wireguard-tools openvpn openssl microsocks nftables make sudo openssh-server tmux
add_tester
cd /root/src || exit 1
expect 'make install' 'installed nslanes 0.0.0-vmtest.*rc=0' -- make -s install VERSION=0.0.0-vmtest
usermod -aG nslanes tester
wg_server srv 51820 10.99.0
wg_tunnel test srv 127.0.0.1:51820 10.99.0.2
wg_tunnel wrong srv 127.0.0.1:51820 10.99.0.3
sed -i "s|^PublicKey = .*|PublicKey = $(wg genkey | wg pubkey)|" /etc/nslanes/tunnels/wrong.conf
printf 'client\nremote 127.0.0.1 1999 tcp-client\nconnect-retry-max 1\n<ca>\n</ca>\n' >/etc/nslanes/tunnels/nowhere.ovpn
# a server that never answers: the start goes on until it is cancelled
ovpn_pki
{
    printf 'client\nproto udp\nremote 203.0.113.1 1194\n'
    for b in ca:ca.crt cert:client.crt key:client.key; do
        printf '<%s>\n' "${b%%:*}"; cat "/root/pki/${b#*:}"; printf '</%s>\n' "${b%%:*}"
    done
} >/etc/nslanes/tunnels/silent.ovpn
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
gone() { ! shows "$1"; }
key 'echo before' Enter
key nslanes Enter
sees 'the list' 'TUNNEL +TYPE +STATE +MODE +PROXY +PROGRAMS'
r tm capture-pane -p -t m
sees 'a wrong key' 'wrong +wg +no reply +permanent'
sees 'a configuration that cannot work' 'nowhere +ovpn +failed'
sees 'a port that is not there' 'absent +port +failed'
sees 'network ports are last' '5 +absent'
expect 'colours' '38;5;14mtest.*38;5;13mabsent' -- tm capture-pane -p -e -t m
check 'the menu has a screen of its own' gone '^before'

# 1 nowhere, 2 silent, 3 test, 4 wrong, 5 absent
key Down
sees 'arrow down' '❯ 2 +silent'
tm send-keys -t m -H 1b; sleep 0.15; tm send-keys -t m -H 5b 42; sleep 1
sees 'an arrow in two pieces' '❯ 3 +test'
tm send-keys -t m -H 1b 5b 31 35 7e; sleep 1    # F5
sees 'F5 is not the number 5' '❯ 3 +test'
key 5
sees 'a number opens the tunnel' 'absent +network port · failed'
sees 'why it failed' 'no network port with the MAC address'
sees 'only a network port can be shared' '7 +Share port'
key Escape
sees 'Esc goes back' 'TUNNEL +TYPE'
key 1
sees 'why OpenVPN failed' 'no PEM data'
key q
sees 'q goes back too' 'TUNNEL +TYPE'

key 3
sees 'the tunnel' 'test +WireGuard · down · on demand'
sees 'the first action is harmless' '❯ 1 +Shell'
sees 'no Firefox here' '2 +Firefox +not installed'
tm send-keys -t m -H 1b 5b 31 35 7e; sleep 1
sees 'F5 runs no action' '6 +Proxy +\[ \]'
key 3
sees 'Start' '✔ test is up until you stop it' 10
sees 'it stays in the screen of the tunnel' 'test +WireGuard · up · by hand'
sees 'its health' 'handshake .* · server 127\.0\.0\.1:51820' 12
sees 'Stop' '4 +Stop +takes the tunnel down'
key 5
sees 'Permanent on' '✔ test is up and starts at every boot' 10
sees 'the box is ticked' '5 +Permanent +\[x\]'
key 6
sees 'Proxy on' 'proxy for test: socks5h://127\.0\.0\.1:1081'
sees 'the proxy in the screen' '6 +Proxy +\[x\] 127\.0\.0\.1:1081 .*listening'
T 'setsid nslanes test sleep 300 >/dev/null 2>&1 </dev/null & sleep 2'
sees 'the program' 'running in it: sleep'
sees 'Stop says what it ends' '4 +Stop +ends sleep'
pause=3 key 1
sees 'a shell in the tunnel' 'a shell in test – exit leaves it'
# shellcheck disable=SC2016    # expanded by the shell in the tunnel
key 'echo in=$NSLANES_TUNNEL' Enter
sees 'really in it' '^in=test'
key exit Enter
sees 'back in the screen of the tunnel' 'test +WireGuard · up · permanent'
key 4
sees 'Stop asks' 'Stop test\? This ends sleep\. +y yes · n no'
key n
sees 'n: nothing happens' '4 +Stop +ends sleep'
expect 'the program still runs' 'rc=0' -- pgrep -xf -u tester 'sleep 300'
key 4; key y
sees 'Stop' '✔ test is down, it starts again at boot \(its proxy is paused: Start resumes it' 15
expect 'the program has ended' 'rc=1' -- pgrep -xf -u tester 'sleep 300'
sees 'the proxy pauses' '6 +Proxy +\[x\] .*paused'
key 5
sees 'Permanent off' '✔ test no longer starts at boot'
pause=3 key 1
key exit Enter
sees 'up on demand can be kept up' '3 +Start +keep it up until you stop it'
key 3
sees 'kept' 'test +WireGuard · up · by hand'
sees 'Start resumed the proxy' '6 +Proxy +\[x\] .*listening'
key 4
sees 'stopped' '✔ test is down'
key Left
sees 'back in the list' 'test +wg +down +on demand +:1081 paused'

echo '##### Ctrl+C cancels a start, not the menu'
key 2
sees 'the silent tunnel' 'silent +OpenVPN · down'
pause=3 key 3
sees 'progress' 'starting silent \(Ctrl\+C cancels\) … [0-9]+ s'
expect 'it is starting' '^activating' -- systemctl is-active nslanes@silent
key C-c
sees 'cancelled' 'silent: cancelled' 15
wait_for 15 is_down silent
expect 'the start is taken back' '^(inactive|failed)' -- systemctl is-active nslanes@silent
sees 'the menu is still there' 'silent +OpenVPN'
key Escape

echo '##### the size of the terminal'
tm resize-window -t m -x 70; sleep 3
r tm capture-pane -p -t m
sees 'narrower: without TYPE' 'TUNNEL +STATE +MODE'
check 'one line per tunnel' test "$(tm capture-pane -p -t m | grep -cE '^.{0,4}[0-9] +(nowhere|silent|test|wrong|absent) ')" = 5
check 'and one heading' test "$(tm capture-pane -p -t m | grep -c TUNNEL)" = 1
tm resize-window -t m -x 50; sleep 3
sees 'narrower still: without MODE' 'TUNNEL +STATE +PROXY'
tm resize-window -t m -x 36; sleep 3
sees 'too small' 'too small'
tm resize-window -t m -x 100; sleep 3
sees 'wide again' 'TUNNEL +TYPE +STATE'
key q
sees 'q ends the menu: the terminal as it was' '^before'
check 'and nothing of the menu' gone 'TUNNEL +TYPE'
key 'stty -a | tr " ;" "\n\n" | grep -xE -- "-?(echo|icanon)" | xargs echo tty:' Enter
sees 'the settings of the terminal are back' 'tty: icanon echo'
expect 'the cursor is visible' '^1' -- tm display-message -p -t m '#{cursor_flag}'
echo '##### Firefox (a stand-in: it only has to run in the tunnel and end when told to)'
cat >/usr/local/bin/firefox <<'EOF'
#!/bin/bash
if [[ $1 == -CreateProfile ]]; then
    mkdir -p ~/.mozilla/firefox/p
    printf '[Profile0]\nName=%s\nIsRelative=1\nPath=p\n' "$2" >~/.mozilla/firefox/profiles.ini
    exit
fi
echo "$*" >~/firefox.args
readlink /proc/self/ns/net >~/firefox.net
while :; do sleep 1; done
EOF
chmod 755 /usr/local/bin/firefox
key 'clear; DISPLAY=:99 nslanes' Enter
sees 'the list again' 'TUNNEL +TYPE'
key 3
sees 'Firefox is offered' '2 +Firefox +starts the tunnel, profile "nslanes"'
key 2
sees 'Firefox runs' '✔ Firefox runs in test' 20
sees 'it is among the programs' 'running in it: firefox'
# shellcheck disable=SC2016    # expanded by the tester's shell
# as the tester: SELinux does not let root's ip, started from a service, look into another process
expect_T 'in the tunnel' 'net:\[[0-9]+\] same' 'n="net:[$(stat -L -c %i /run/netns/test)]"; echo "$n $([ "$n" = "$(cat ~/firefox.net)" ] && echo same)"'
expect 'with a profile of its own' '^-P nslanes' -- cat /home/tester/firefox.args
expect 'which keeps its window here' 'disable-workspace-management' -- cat /home/tester/.mozilla/firefox/p/user.js
key 4
sees 'Stop asks because of it' 'Stop test\? This ends firefox\.'
key y
sees 'both are gone' '✔ test is down' 15
expect 'Firefox has ended' 'rc=1' -- pgrep -u tester -x firefox
key Escape

echo '##### Share port: sudo with a password'
# the name decides: the rule of nslanes comes later and stays without a password
# (openSUSE asks for the password of root instead: targetpw)
printf 'Defaults:tester !targetpw\ntester ALL=(ALL:ALL) ALL\n' >/etc/sudoers.d/40-tester; chmod 440 /etc/sudoers.d/40-tester
echo 'tester:Heslo-123' | chpasswd
key 5
sees 'the port is not shared' '7 +Share port +\[ \]'
key 7
sees 'sudo asks' 'nslanes --port absent share – sudo may ask for your password' 10
sees 'for the password' '[Pp]assword.*:'
key C-c
sees 'Ctrl+C there: back in the menu, nothing changed' '7 +Share port +\[ \]' 10
key 7
sees 'sudo asks again' '[Pp]assword.*:' 10
key 'Heslo-123' Enter
sees 'the password: shared' '7 +Share port +\[x\]' 15
check 'the password is not on the screen' gone 'Heslo'
key 7
sees 'and back (sudo remembers)' '7 +Share port +\[ \]' 15
key Escape

echo '##### the configuration of the tunnel on the screen is removed'
key 4
sees 'the tunnel is open' 'wrong +WireGuard'
rm /etc/nslanes/tunnels/wrong.conf
sees 'back in the list' 'TUNNEL +TYPE'
check 'without it' gone 'wrong +wg'
expect 'it still runs' '^active' -- systemctl is-active nslanes@wrong
expect_T 'and can be stopped' 'wrong is down.*rc=0' 'nslanes --stop -y wrong'
printf 'wrong name\n' >/etc/nslanes/tunnels/Not_Good.conf
sees 'a new file nslanes cannot use is said' 'Not_Good\.conf is not used'
rm /etc/nslanes/tunnels/Not_Good.conf

echo '##### the terminal is closed while a tunnel starts'
key 2
sees 'the silent tunnel again' 'silent +OpenVPN'
pause=3 key 3
expect 'it is starting' '^activating' -- systemctl is-active nslanes@silent
tm kill-server
wait_for 20 is_down silent
expect 'the start is taken back' '^(inactive|failed)' -- systemctl is-active nslanes@silent
no_menu() { ! pgrep -u tester -f '/nslanes( |$)'; }
wait_for 10 no_menu
check 'nothing of the menu is left' no_menu
r pgrep -a -u tester
failed_units nslanes@nowhere.service nslanes@absent.service nslanes@silent.service
denials
end_test
