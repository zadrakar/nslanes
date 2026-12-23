#!/bin/bash -p
# SPDX-License-Identifier: MIT
#
# nslanes-helper – the root part of nslanes: tunnels in network namespaces, programs in them, proxies
#
# bash -p: no functions or BASH_ENV from the environment. dhcpcd's script gets an environment its unprivileged
# part builds from what the network sent; bash must not take code from it.
#
# Called by the user command nslanes through sudo (members of the group nslanes, see the sudoers file):
#   run [-4|-6] TUNNEL COMMAND [ARGS...]   run a command in the tunnel as the calling user
#   start|stop|enable|disable TUNNEL       bring a tunnel up or down, make it permanent or on demand
#   proxy-on|proxy-off TUNNEL              the SOCKS5 proxy of a tunnel on 127.0.0.1
#   list                                   the configured tunnels
#   selftest                               whether -4/-6 work on this system
#   --version                              "nslanes VERSION api N"
# Called by an administrator (sudo with a password; not in the group's sudoers rule):
#   port TUNNEL share|keep                 who has a network port while its tunnel is down (nslanes --port)
# Called only from its own systemd units (refused anywhere else):
#   up|down TUNNEL                         nslanes@TUNNEL.service
#   ovpn-up TUNNEL …                       OpenVPN's up script inside nslanes@TUNNEL.service
#   (no arguments, NSLANES_LINK=TUNNEL)    dhcpcd's script inside nslanes@TUNNEL.service (a network port)
#   proxy TUNNEL                           nslanes-proxy@TUNNEL.service
#   reap-start TUNNEL                      nslanes-proxy@TUNNEL.service (ExecStopPost)
#   reap TUNNEL                            nslanes-reap-TUNNEL.service (transient, started by the helper)
#
# A tunnel is /etc/nslanes/tunnels/TUNNEL.conf (WireGuard, wg-quick format) or TUNNEL.ovpn (OpenVPN, with the
# credentials in TUNNEL.auth when the provider needs them). The tunnel device (wg-TUNNEL, ov-TUNNEL) is created
# in the main network, where the encrypted socket stays, and is then moved into the namespace TUNNEL, which
# contains only lo and the tunnel: when the tunnel goes down, programs in it have no network at all. The main
# network's routes, addresses, DNS and firewall are never changed. DNS and nsswitch for the
# namespace live in /etc/netns/TUNNEL/, which ip netns exec puts in place of the files in /etc (a system without
# /etc/nsswitch.conf keeps its default: nslanes checks it).
#
# OpenVPN runs in the main network for the whole life of the tunnel, as a child of this helper (the unit's main
# process); its up script (ovpn-up) moves the device into the namespace and configures it, at every reconnect.
# The configuration is never given to OpenVPN as it is: a copy keeps only an allowlist of directives, because
# others (up, plugin, management …) would run code as root or open the tunnel to other users.
#
# A tunnel can also be a network port of the machine, TUNNEL.link: the whole port moves into the namespace, so
# programs there reach only the network on that cable, which the main network never sees (a device on the desk
# with the same address as one in production, a colleague's network). Static addresses or DHCP: dhcpcd runs for
# the life of the tunnel as a child of this helper, with this helper as its script.
#
# An on-demand tunnel comes up with the first program (or proxy connection) and goes down once nothing has run in it
# for a while: a watcher (reap, a transient unit) looks after it. One started by hand (start) is held: it stays up
# until it is stopped. A permanent one is an enabled unit; it comes up without a network too and connects later.
#
# The source is in parts, src/helper/*.sh, which make install puts together in the order of their names.
#
# Errors of the helper itself end with exit status 125, so that nslanes can tell them from the program's own.
#
# The interpreter is /bin/bash, never "env bash": sudo without secure_path would keep the caller's PATH.
set -euo pipefail
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH LC_ALL=C
umask 022

VERSION='@VERSION@'
API=4
HELPER='@LIBEXECDIR@/nslanes-helper'

conf_dir=/etc/nslanes/tunnels
settings_file=/etc/nslanes/nslanes.conf
run_dir=/run/nslanes             # root 0755; everything at run time lives here
runs_dir=$run_dir/runs           # root 0700: markers of running commands, <tunnel>.<PID>, and the locks
tmp_dir=$run_dir/tmp             # per-run files of -4/-6, self-test
paused_dir=$run_dir/paused       # proxies paused by "stop" (world-readable flags for nslanes; gone at reboot)
held_dir=$run_dir/held           # tunnels started by hand (world-readable flags for nslanes)
owned_dir=$run_dir/owned         # namespaces nslanes created: <tunnel>; others of the same name are never touched
ovpn_dir=$run_dir/ovpn           # root 0700: the sanitised copies of OpenVPN configurations
health_dir=$run_dir/health       # root:nslanes 0750: how each tunnel does, one file per tunnel (see health_write)
dropin_dir=/etc/systemd/system   # the proxy's port: nslanes-proxy@TUNNEL.socket.d/port.conf
name_re='^[a-z0-9][a-z0-9-]{0,11}$'    # the interface names wg-TUNNEL, ov-TUNNEL may have at most 15 characters
nobody=65534                     # nobody/nogroup on Arch, Debian, Fedora

unit_tunnel=''                   # the tunnel, in the main process of its unit: die records why it failed

# printable TEXT – without control characters: parts of messages come from configurations, servers and the network, and
# messages end on terminals. The locale is C: the two bytes of U+0080–U+009F (more control characters) by hand.
printable() {
    local s=${1//[[:cntrl:]]/?}
    printf '%s' "${s//$'\xc2'[$'\x80'-$'\x9f']/?}"
}
die() {
    [[ -z $unit_tunnel ]] || reason_write "$unit_tunnel" "$*"
    echo "nslanes: $(printable "$*")" >&2
    exit 125
}
warn() { echo "nslanes: $(printable "$*")" >&2; }
# uptime_now – sets up_now to the seconds since boot, suspend included: a clock nobody can set
up_now=0
uptime_now() { read -r up_now _ </proc/uptime; up_now=${up_now%.*}; }

