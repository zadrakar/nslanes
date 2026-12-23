#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# nslanes – run programs through VPN tunnels, each tunnel in its own network namespace, and manage the tunnels
#
# Usage:
#   nslanes                     in a terminal: the tunnels with their state, refreshed every 2 s; ↑↓ select a
#                               tunnel, Enter or → offers what can be done with it: start or stop it, end the
#                               programs in it, make it permanent or on demand, switch its proxy on or off, open
#                               a shell or Firefox in it, share its network port or keep it (--port); ← or Esc
#                               goes back. VPN tunnels first, then network ports, each in its own colour. STATE
#                               tells when a running tunnel has a problem: no reply (the server does not answer),
#                               offline (this machine has no network), reconnect, no lease, no cable.
#                               Without a terminal: the overview only.
#   nslanes TUNNEL              a shell in the tunnel (whatever you start from it goes through the tunnel)
#   nslanes TUNNEL COMMAND...   a command in the tunnel, arguments passed unchanged
#   nslanes TUNNEL firefox ...  Firefox with its own profile "nslanes" (-P nslanes is added; another profile:
#                               NSLANES_FIREFOX_PROFILE=NAME, or -P NAME yourself)
#   nslanes -4|-6 TUNNEL ...    the same, but the program uses only IPv4 / only IPv6 (also --ipv4, --ipv6);
#                               other programs in the tunnel are not affected. Optional: not every system can
#                               do it (nslanes --version tells). sudo and setuid programs do not work in it.
#   nslanes --proxy             the proxies: socks5://127.0.0.1:PORT of every tunnel that has one on
#   nslanes --proxy TUNNEL on|off
#                               a SOCKS5 proxy into the tunnel on 127.0.0.1 in the main network, for programs
#                               that must stay outside or use several tunnels at once. The port is chosen at the
#                               first "on" and stays. The first connection brings the tunnel up; 5 minutes after
#                               the last one an on-demand tunnel goes down. "on" lasts across reboots.
#   nslanes --port              network ports (TUNNEL.link): only for nslanes, or shared with the main network
#   nslanes --port TUNNEL keep|share
#                               keep: the port is only for nslanes, NetworkManager leaves it alone; share: the
#                               main network (NetworkManager) uses it while no tunnel has it, the tunnel takes
#                               it when it starts. Asks for your sudo password: an administrator decides.
#   nslanes --list              the names of the configured tunnels
#   nslanes --version           versions and whether -4/-6 are available
#
# Examples:
#   nslanes warp firefox
#   nslanes warp curl -s https://www.cloudflare.com/cdn-cgi/trace    # warp=on
#   nslanes -4 warp firefox                                          # a site that misbehaves over IPv6
#   nslanes --proxy warp on && curl -x socks5h://127.0.0.1:1081 https://www.cloudflare.com/cdn-cgi/trace
#
# Tunnels:
#   An on-demand tunnel comes up with the first program (or proxy connection) and goes down after the last one
#   ends; a permanent one runs all the time. Programs in a tunnel have no other network: when it goes down, they
#   have none. The root work is done by nslanes-helper through sudo (members of the group nslanes); it switches
#   back to you before running the program.
#
# Files:
#   /etc/nslanes/tunnels/TUNNEL.conf
#                               a WireGuard tunnel (wg-quick format)
#   /etc/nslanes/tunnels/TUNNEL.ovpn
#                               an OpenVPN tunnel (a client configuration)
#   /etc/nslanes/tunnels/TUNNEL.auth
#                               its user name and password (two lines), when the provider needs them
#   /etc/nslanes/tunnels/TUNNEL.link
#                               a network port of this machine with whatever is on its cable, which the rest of
#                               the system does not see
#   /etc/nslanes/nslanes.conf   settings
#
# Environment:
#   NSLANES_FIREFOX_PROFILE     the Firefox profile to use instead of "nslanes"
#   NSLANES_TUNNEL              set in the programs: the name of the tunnel they run in
#   NSLANES_IP                  set in the programs with -4/-6: 4 or 6
#
# Exit status:
#   The exit status of the program that ran in the tunnel, or:
#   1                           an error of nslanes
#   125                         an error of the helper (it did not run the program); 1 when standard error is not
#                               a terminal
set -euo pipefail

VERSION='@VERSION@'
helper='@LIBEXECDIR@/nslanes-helper'
api_min=1
ff_profile=${NSLANES_FIREFOX_PROFILE:-nslanes}

# Inner step: already runs in the tunnel as you, but with the clean environment from the helper.
# Restores the original environment variables and umask (the first entry) and runs the command.
if [[ ${1:-} == --inside ]]; then
    mapfile -d '' -t vars <"$2"
    rm -f -- "$2"
    shift 2
    if [[ ${vars[0]:-} =~ ^NSLANES_UMASK=([0-7]{3,4})$ ]]; then
        umask "${BASH_REMATCH[1]}"
        vars=("${vars[@]:1}")
    fi
    # env would take a command with = in its path for one more variable
    # shellcheck disable=SC2016    # expanded by the inner bash
    [[ $1 != *=* || ! -f $1 ]] || set -- /bin/bash -c 'exec "$@"' bash "$@"
    exec env -i "${vars[@]}" "$@"
fi

die() {
    echo "nslanes: ${*//[[:cntrl:]]/?}" >&2    # names of files and what is in them
    # started without a terminal (a menu, a panel): show the error as a notification
    [[ -t 2 ]] || notify-send -a nslanes -i dialog-error nslanes "$*" 2>/dev/null || true
    exit 1
}

usage() { sed -n '3,/^set -/{/^set -/d;s/^# \{0,1\}//p}' "$0"; }
self=$(readlink -f -- "$0")

# The helper must be reachable through sudo and new enough; otherwise say why.
helper_api=
check_helper() {
    local out
    [[ -z $helper_api ]] || return 0
    # tunnels are systemd units: another init system (sysvinit on MX Linux or Devuan, OpenRC, runit) cannot run them
    [[ -d /run/systemd/system ]] ||
        die "this system does not run systemd as its init system – nslanes needs it (its tunnels are systemd units)"
    [[ -x $helper ]] || die "$helper is missing – nslanes is not installed completely"
    if ! out=$(sudo -n "$helper" --version 2>/dev/null); then
        if [[ " $(id -nG) " != *" nslanes "* ]]; then
            if [[ ",$(getent group nslanes | cut -d: -f4)," == *",$(id -un),"* ]]; then
                die "you were added to the group nslanes, but this session started before – log in again"
            fi
            die "you are not in the group nslanes (sudo usermod -aG nslanes $(id -un), then log in again)"
        fi
        die "cannot run $helper through sudo (is /etc/sudoers.d/50-nslanes missing?)"
    fi
    helper_api=${out##* api }
    [[ $helper_api =~ ^[0-9]+$ ]] && (( helper_api >= api_min )) ||
        die "the installed helper is older than nslanes – reinstall nslanes"
}
h() { check_helper; sudo -n "$helper" "$@"; }

# printable TEXT – text nslanes did not write itself (names of programs, what a server or a web page said) without
# control characters: they could move the cursor or worse
printable() { printf '%s' "${1//[![:print:]]/?}"; }

