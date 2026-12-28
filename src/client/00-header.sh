#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# nslanes – run programs through VPN tunnels, each tunnel in its own network namespace, and manage the tunnels
#
# Usage:
#   nslanes                     in a terminal: a menu of the tunnels with their state, refreshed every 2 s; ↑↓ or a
#                               number select a tunnel, Enter opens it: a shell or Firefox in it, start or stop it,
#                               permanent, its proxy, sharing its network port. Without a terminal: the overview,
#                               as --status.
#   nslanes TUNNEL              a shell in the tunnel (whatever you start from it goes through the tunnel)
#   nslanes TUNNEL COMMAND...   a command in the tunnel, arguments passed unchanged
#   nslanes TUNNEL firefox ...  Firefox with its own profile "nslanes" (-P nslanes is added; another profile:
#                               NSLANES_FIREFOX_PROFILE=NAME, or -P NAME yourself)
#   nslanes -4|-6 TUNNEL ...    the same, but the program uses only IPv4 / only IPv6 (also --ipv4, --ipv6);
#                               other programs in the tunnel are not affected. Optional: not every system can
#                               do it (nslanes --version tells). sudo and setuid programs do not work in it.
#   nslanes --status            the tunnels with their state, mode, proxy and your programs. STATE tells when a
#                               running tunnel has a problem: no reply (the server does not answer), offline (this
#                               machine has no network), connecting, no lease, no cable. MODE: on demand, by hand
#                               (started with --start or in the menu), permanent.
#   nslanes --start TUNNEL      bring the tunnel up until you stop it, also with nothing running in it
#   nslanes --stop [-y] TUNNEL  end your programs in it, asking first (-y: without asking), and take it down. Its
#                               proxy pauses until the next --start.
#   nslanes --permanent TUNNEL on|off
#                               on: up now and after every boot. off: only the next boot changes, a running tunnel
#                               stays up until you stop it.
#   nslanes --proxy [TUNNEL]    the proxies that are on: socks5h://127.0.0.1:PORT and what they do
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
#   nslanes --list              only the names of the tunnels, for scripts
#   nslanes --version           versions and whether -4/-6 are available
#
# Examples:
#   nslanes warp firefox
#   nslanes warp curl -s https://www.cloudflare.com/cdn-cgi/trace    # warp=on
#   nslanes -4 warp firefox                                          # a site that misbehaves over IPv6
#   nslanes --proxy warp on && curl -x socks5h://127.0.0.1:1081 https://www.cloudflare.com/cdn-cgi/trace
#
# Tunnels:
#   An on-demand tunnel comes up with the first program (or proxy connection) and goes down about 10 seconds after
#   the last one ends. One started by hand stays up until you stop it, a permanent one runs all the time. Programs
#   in a tunnel have no other network: when it goes down, they have none. The root work is done by nslanes-helper
#   through sudo (members of the group nslanes); it switches back to you before running the program.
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
#   127                         the command was not found
set -euo pipefail
# The source is in parts, src/client/*.sh, which make install puts together in the order of their names.

VERSION='@VERSION@'
helper='@LIBEXECDIR@/nslanes-helper'
api_min=4
ff_profile=${NSLANES_FIREFOX_PROFILE:-nslanes}

# Inner step: already runs in the tunnel as you, but with the clean environment from the helper. Restores the original
# environment and umask (the first entry of the file) and becomes the command. The variables are exported here: as
# arguments of env everybody would see them in ps for a moment. Only names that bash cannot hold, or that mean something
# to it, go through env (they are no secrets).
# (--inside-shell: says where the shell is, which looks like any other one)
if [[ ${1:-} == @(--inside|--inside-shell) ]]; then
    nsl_step=$1
    shift
    mapfile -d '' -t nsl_vars <"$1"
    rm -f -- "$1"
    shift
    if [[ ${nsl_vars[0]:-} =~ ^NSLANES_UMASK=([0-7]{3,4})$ ]]; then
        umask "${BASH_REMATCH[1]}"
        nsl_vars=("${nsl_vars[@]:1}")
    fi
    for nsl_n in $(compgen -e); do export -n "${nsl_n?}"; done
    nsl_rest=()
    # exact names where they are few: OPTIONS_TOKEN or COMP_KEY_ID may well be secrets
    nsl_own='^(_|nsl_.*|BASH(OPTS|PID|_.*)?|COMP_(CWORD|KEY|LINE|POINT|TYPE|WORDBREAKS|WORDS)|DIRSTACK|EPOCH(REALTIME|SECONDS)'
    nsl_own+='|E?UID|EXECIGNORE|FUNC(NAME|NEST)|GROUPS|HISTCMD|IFS|LANG|LC_.*|LINENO'
    nsl_own+='|OPT(ARG|ERR|IND)|PIPESTATUS|POSIXLY_CORRECT|PPID|S?RANDOM|SECONDS|SHELLOPTS|SHLVL)$'
    for nsl_v in "${nsl_vars[@]}"; do
        nsl_n=${nsl_v%%=*}
        if [[ $nsl_n =~ ^[A-Za-z_][A-Za-z0-9_]*$ && ! $nsl_n =~ $nsl_own ]]; then export "${nsl_v?}"
        else nsl_rest+=("$nsl_v"); fi
    done
    [[ $nsl_step == --inside || ! -t 2 ]] || echo "nslanes: a shell in $NSLANES_TUNNEL – exit leaves it" >&2
    # env would take a command with = in its name for one more variable: something harmless in between
    [[ $1 != *=* ]] || set -- /usr/bin/nice -n 0 "$@"
    exec /usr/bin/env -u SHLVL "${nsl_rest[@]}" "$@"    # bash itself exports SHLVL
fi

# Where its temporary files go: not to somebody else's runtime directory (XDG_RUNTIME_DIR is left over after su), whose
# owner could replace them
nsl_tmp=/tmp
[[ ! -d ${XDG_RUNTIME_DIR:-} || ! -O $XDG_RUNTIME_DIR ]] || nsl_tmp=$XDG_RUNTIME_DIR

# notify TEXT – an error of a program started without any terminal (a launcher, a panel) as a notification; when the menu
# started it, into the menu's file
notify() {
    if [[ -n ${NSLANES_ERRFILE:-} ]]; then
        [[ ! -w $NSLANES_ERRFILE ]] || printf '%s\n' "$1" >"$NSLANES_ERRFILE"
    elif [[ ! -t 0 && ! -t 1 && ! -t 2 && -n ${DISPLAY:-}${WAYLAND_DISPLAY:-} ]]; then
        # (it may quote a server; some desktops take <…> for markup)
        notify-send -a nslanes -i dialog-error nslanes "${1//</‹}" 2>/dev/null || true
    fi
}
# die TEXT – with the exit status 1; die_with STATUS TEXT
die() { die_with 1 "$@"; }
die_with() {
    local rc=$1
    shift
    [[ -z ${in_menu:-} ]] || menu_suspend    # the message must stay on the terminal
    to_plain "$*"    # names of files and what is in them
    printf 'nslanes: %s\n' "$plain" >&2
    notify "$*"
    exit "$rc"
}

help() {
    cat <<'EOF'
nslanes – run programs through VPN tunnels, each in its own network namespace

  nslanes                       the menu: all tunnels and what can be done with them
  nslanes TUNNEL                a shell in the tunnel
  nslanes TUNNEL COMMAND...     a command in it (firefox gets a profile of its own)
  nslanes -4|-6 TUNNEL ...      this program uses only IPv4 / only IPv6

  nslanes --status              the tunnels, their state, proxies and programs
  nslanes --start TUNNEL        bring it up until you stop it
  nslanes --stop [-y] TUNNEL    end its programs and take it down (-y: do not ask)
  nslanes --permanent TUNNEL on|off     up now and after every boot
  nslanes --proxy [TUNNEL [on|off]]     SOCKS5 proxy into it on 127.0.0.1
  nslanes --port [TUNNEL keep|share]    network port: only for nslanes, or shared
  nslanes --list                the names of the tunnels
  nslanes --version             versions, and whether -4/-6 work here

A tunnel comes up with its first program and goes down after the last one, unless
it was started by hand or is permanent.
Tunnels: /etc/nslanes/tunnels/NAME.conf (WireGuard), NAME.ovpn (OpenVPN),
NAME.link (network port). More: man nslanes
EOF
}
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
        [[ $(</proc/self/status) != *$'\nNoNewPrivs:\t1'* ]] ||
            die "sudo cannot work in this shell${NSLANES_IP:+ (it was started with -$NSLANES_IP)} – run nslanes outside it"
        if [[ " $(id -nG) " != *" nslanes "* ]]; then
            if [[ ",$(getent group nslanes | cut -d: -f4)," == *",$(id -un),"* ]]; then
                die "you were added to the group nslanes, but this session started before – log in again" \
                    "(log out completely, tmux too), or for this shell alone: newgrp nslanes"
            fi
            die "you are not in the group nslanes: sudo usermod -aG nslanes $(id -un), then log in again"
        fi
        die "cannot run $helper through sudo (is /etc/sudoers.d/50-nslanes missing?)"
    fi
    helper_api=${out##* api }
    [[ $helper_api =~ ^[0-9]+$ ]] && (( helper_api >= api_min )) ||
        die "the installed helper is older than nslanes – reinstall nslanes"
}
h() { sudo -n "$helper" "$@"; }    # after check_helper
