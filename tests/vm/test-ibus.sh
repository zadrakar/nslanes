#!/bin/bash
# nslanes VM test of typing in a tunnel: a GTK window on a hidden display (Xvfb) takes its keys through ibus, as Firefox
# does. ibus runs outside the tunnel; where it listens on an abstract socket (Ubuntu 22.04), a program in the tunnel cannot
# reach it and would take no keys – nslanes sends it through the portal of ibus on the session bus. Real key presses, and
# what is in the window afterwards.
# shellcheck disable=SC1091,SC2016    # /etc/os-release of the VM; expanded in tester's shell
# output through a pipe to the second serial port: programs SELinux confines may write into a pipe,
# not onto the port itself (the denial is not even logged)
exec > >(exec cat >/dev/ttyS1) 2>&1
echo "=== NSLANES-TEST START $(. /etc/os-release; echo "$PRETTY_NAME") $(uname -r) util-linux $(setpriv --version | awk '{print $NF}')"
mkdir -p /root/src && tar xf /root/nslanes.tar -C /root/src || exit 1
. /root/src/tests/vm/lib.sh || exit 1
selinux_info
pkgs wireguard-tools microsocks nftables make python3 sudo openssh-server \
    ibus ibus-gtk3 xvfb xdotool python3-gi gir1.2-gtk-3.0 dbus-user-session
add_tester
cd /root/src || exit 1
expect 'make install' 'installed nslanes 0.0.0-vmtest.*rc=0' -- make -s install VERSION=0.0.0-vmtest
usermod -aG nslanes tester
cd /root || exit 1
wg_server wgsrv 51820 10.99.0
wg_tunnel test wgsrv 127.0.0.1:51820 10.99.0.2
pkgver ibus

echo '##### a desktop without a screen: the session bus, a display, ibus'
# the session bus stays for the whole test, not only while tester is logged in
loginctl enable-linger tester
wait_for 20 test -S "/run/user/$(id -u tester)/bus"
cat >/home/tester/desktop <<'EOF2'
export XDG_RUNTIME_DIR=/run/user/$(id -u) DISPLAY=:7 GSETTINGS_BACKEND=memory NO_AT_BRIDGE=1
export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus
export GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus
unset XDG_CACHE_HOME IBUS_USE_PORTAL
EOF2
cat >/usr/local/bin/typing <<'EOF2'
#!/usr/bin/python3
# a window with one line of text: gets the focus, then "abc" is typed; prints what arrived
import os, subprocess, gi
gi.require_version("Gtk", "3.0"); gi.require_version("GdkX11", "3.0")
from gi.repository import GdkX11, GLib, Gtk
window, entry, ticks = Gtk.Window(), Gtk.Entry(), 0
def tick():    # four times a second
    global ticks
    if not window.has_toplevel_focus() and ticks < 40:
        subprocess.Popen(["xdotool", "windowfocus", str(window.get_window().get_xid())])
        return True
    ticks += 1
    if ticks == 6:
        subprocess.Popen(["xdotool", "type", "--delay", "50", "abc"])
    if ticks < 40 and entry.get_text() != "abc":
        return True
    module = "im-ibus" in open("/proc/self/maps").read()
    print(f"typed [{entry.get_text()}] focus {window.has_toplevel_focus()} ibus module {module}",
          f"portal [{os.environ.get('IBUS_USE_PORTAL', 'unset')}]")
    Gtk.main_quit()
window.add(entry); window.show_all(); entry.grab_focus()
GLib.timeout_add(250, tick)
Gtk.main()
EOF2
chmod 755 /usr/local/bin/typing
T '. ~/desktop
systemctl --user import-environment DISPLAY GTK_IM_MODULE GSETTINGS_BACKEND
busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus UpdateActivationEnvironment "a{ss}" 1 DISPLAY :7
setsid Xvfb :7 -screen 0 800x600x24 -nolisten tcp >~/xvfb.log 2>&1 </dev/null &
for i in $(seq 40); do xdotool getdisplaygeometry 2>/dev/null && break; sleep 0.5; done
ibus-daemon --daemonize --xim --panel disable >~/ibus.log 2>&1 </dev/null    # otherwise it ends with this shell
for i in $(seq 40); do ibus engine xkb:us::eng 2>/dev/null && break; sleep 0.5; done'
expect_T 'ibus runs' 'xkb:us::eng.*rc=0' '. ~/desktop; ibus engine'
# without ibus the window would take the keys itself, and everything below would pass
if ! as tester '. ~/desktop; ibus engine' >/dev/null 2>&1; then cat /home/tester/ibus.log; end_test; exit 1; fi
# where it listens: @… is an abstract socket, which belongs to the main network's namespace
grep -oE '[@/][^ ]*/ibus/dbus-[^ ]*' /proc/net/unix | sort | uniq -c
abstract=
if grep -qF ' @/home/tester/.cache/ibus/dbus-' /proc/net/unix; then abstract=1; echo 'an abstract socket'; else echo 'a socket with a file'; fi
# at least one system must have what this test is about
if [[ $(. /etc/os-release; echo "$ID $VERSION_ID") == 'ubuntu 22.04' ]]; then check 'ibus has an abstract socket here' test -n "$abstract"; fi

echo '##### typing'
good='typed \[abc\] focus True ibus module True'
expect_T 'outside a tunnel' "$good portal \[unset\].*rc=0" '. ~/desktop; timeout 60 typing'
if [[ -n $abstract ]]; then
    # without this one failing the others would prove nothing
    expect_T 'in a tunnel, straight to ibus: no keys' 'typed \[\] focus True ibus module True portal \[unset\]' '. ~/desktop; timeout 60 nslanes test env -u IBUS_USE_PORTAL typing'
    portal=1
else
    portal='unset'
fi
expect_T 'in a tunnel' "$good portal \[$portal\].*rc=0" '. ~/desktop; timeout 60 nslanes test typing'
expect_T 'in a tunnel, from a terminal with another XDG_CACHE_HOME' "$good portal \[$portal\].*rc=0" '. ~/desktop; XDG_CACHE_HOME=~/.cache/AppImage-Cache timeout 60 nslanes test typing'
expect_T 'in a tunnel, the portal chosen by the user' "$good portal \[1\].*rc=0" '. ~/desktop; IBUS_USE_PORTAL=1 timeout 60 nslanes test typing'
r tail -n 5 /home/tester/xvfb.log /home/tester/ibus.log

failed_units
denials
end_test
