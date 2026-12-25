#!/bin/bash
# SPDX-License-Identifier: MIT
# tools.sh – what is around the two programs: tools/changelog-section (the text of a release), tools/check-options (does it
# notice a missing option), tests/vm/dhcp-check.py (what dhcpcd sent) and the verdicts of the VM tests, and make
# install-files, check-installed: which files, with which modes, and that a second install keeps the settings.
# shellcheck disable=SC2016,SC2030,SC2031,SC2034,SC2128,SC2178,SC2317,SC2329    # looked for in files as it is; lib.sh has an array out in a function
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
t=$(mktemp -d) && trap 'rm -rf "${t:?}"' EXIT
umask 022
bad=0 nl=$'\n'
complain() { echo "tools.sh: $*" >&2; bad=1; }
is() { [[ $3 == "$2" ]] || complain "$1: expected '$2', got '$3'"; }
has() { [[ $3 == *"$2"* ]] || complain "$1: expected something with '$2', got '$3'"; }
in_sub() { out=$("$@" 2>&1); rc=$?; }

# --- the changelog's sections ---
mkdir -p "$t/c/tools"; cp tools/changelog-section "$t/c/tools/"
cat >"$t/c/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

- not yet

## [1.2.0] - 2026-01-02


### Added

- a thing, see [1.1.0]

## [1.1.0] - 2025-12-31

## [1.0.10] - 2025-11-01
- ten
## [1.0.1] - 2025-10-01
- one

[Unreleased]: https://x.example/compare
[1.0.1]: https://x.example/1.0.1
EOF
section() { in_sub "$t/c/tools/changelog-section" "$@"; }
section 1.2.0;        is 'changelog: a section' "0|### Added$nl$nl- a thing, see [1.1.0]" "$rc|$out"
section --date 1.2.0; is 'changelog: its date' '0|2026-01-02' "$rc|$out"
section 1.0.1;        is 'changelog: the last section, without the links' '0|- one' "$rc|$out"
section 1.0.10;       is 'changelog: a longer number' '0|- ten' "$rc|$out"
section 1.1.0;        is 'changelog: an empty section: status' 1 "$rc"; has 'changelog: an empty section' 'is empty' "$out"
section Unreleased;   is 'changelog: no date: status' 1 "$rc"; has 'changelog: no date' 'has no date' "$out"
section 9.9.9;        is 'changelog: no such section: status' 1 "$rc"; has 'changelog: no such section' 'has no section [9.9.9]' "$out"
section 1.0;          is 'changelog: the beginning of a number' 1 "$rc"
section;              is 'changelog: no version' 2 "$rc"

# --- the lists of the options ---
options() {    # options NAME FILE SED WANTED – check-options after a change of FILE
    rm -rf "${t:?}/o"; mkdir -p "$t/o/src"; cp -R tools completions README.md "$t/o/"; cp -R src/client "$t/o/src/"
    sed -i "$3" "$t/o/$2"; in_sub "$t/o/tools/check-options"
    is "check-options, $1: status" "$([[ -z $4 ]]; echo $?)" "$rc"; has "check-options, $1" "$4" "$out"
}
options 'as it is'                      README.md '' ''
options 'missing in the zsh completion' completions/_nslanes 's/--permanent/--xx/g' 'completions/_nslanes: --permanent is missing'
options 'missing in the bash completion' completions/nslanes.bash 's/--list/--xx/g' 'completions/nslanes.bash: --list is missing'
options 'missing in README'             README.md 's/--stop/--xx/g' 'README.md (Usage): --stop is missing'
options 'missing in --help'             src/client/00-header.sh '/^help() {/,/^EOF/s/--port/xx/' 'help(): --port is missing'
options 'only in --help'                src/client/00-header.sh '/^help() {/,/^EOF/s/--list/--lists/' 'help() has --lists'

# --- the recorded DHCP messages: a pcap file made here ---
python3 - "$t" <<'EOF'
import struct, sys
def packet(src, options=None, port=68, kind=b'\x08\x00', proto=17):
    dhcp = b'\0' * 236 + b'\x63\x82\x53\x63' + (options or b'') + b'\xff'
    udp = struct.pack('>HHHH', port, 67, 8 + len(dhcp), 0) + dhcp
    ip = bytes([0x45, 0]) + b'\0' * 7 + bytes([proto]) + b'\0\0' + bytes(map(int, src.split('.'))) + b'\xff' * 4
    return b'\0' * 12 + kind + ip + udp
def write(name, *packets):
    with open(f'{sys.argv[1]}/{name}.pcap', 'wb') as f:
        f.write(b'\0' * 24)
        for p in packets:
            f.write(struct.pack('<IIII', 0, 0, len(p), len(p)) + p)
def option(code, value): return bytes([code, len(value)]) + value
first, last, other = packet('10.0.2.50', port=1), packet('10.0.2.49', port=1), '0.0.0.0'
good = option(53, b'\1') + b'\0\0' + option(55, b'\1\3')
write('good', first, packet(other, good), packet(other, good), last)
write('name', first, packet(other, good + option(12, b'vm')), last)
write('vendor', first, packet(other, good + option(60, b'dhcpcd-10')), last)
write('client-id', first, packet(other, good + option(61, b'\1abc')), last)
write('hidden-name', first, packet(other, good + option(81, b'\0\0\0my-host.lan')), last)
# what others send before and after the test does not count
write('others', packet(other, option(12, b'x')), first, packet(other, good), last, packet(other, option(12, b'x')))
write('not-dhcp', first, packet(other, option(12, b'x'), port=1234), packet(other, option(12, b'x'), kind=b'\x86\xdd'), packet(other, good, proto=6), last)
write('nothing', packet(other, good), last)
EOF
dhcp() {    # dhcp FILE STATUS WANTED
    in_sub tests/vm/dhcp-check.py "$t/$1.pcap" 10.0.2.50 10.0.2.49 my-host
    is "dhcp-check, $1: status" "$2" "$rc"; has "dhcp-check, $1" "$3" "$out"
}
dhcp good 0 '2 DHCP messages from clients, options [53, 55]; no host name'
dhcp name 1 'NOT EXPECTED: options [12]'
dhcp vendor 1 'NOT EXPECTED: options [60]'
dhcp client-id 1 'NOT EXPECTED: options [61]'
dhcp hidden-name 1 'NOT EXPECTED: options [81]'
dhcp others 0 '1 DHCP messages'
dhcp not-dhcp 1 '0 DHCP messages'
dhcp nothing 1 '0 DHCP messages'

# --- the verdicts of the VM tests: a check that cannot fail would be worth nothing ---
verdicts() {    # verdicts CODE – what it says, and the counts
    out=$(. tests/vm/lib.sh; sleep() { :; }; eval "$1" | grep -E '^(PASS|FAIL|WARN)' ; eval "$1" >/dev/null; end_test | grep RESULT)
}
verdicts "expect a 'b.*rc=0' -- echo abc";    has 'expect: a match' 'PASS a' "$out"; has 'expect: a match, counted' 'pass=1 fail=0 warn=0' "$out"
verdicts "expect a 'x' -- echo abc";          has 'expect: no match' 'FAIL a (expected x)' "$out"; has 'expect: no match, counted' 'pass=0 fail=1 warn=0' "$out"
verdicts "expect a 'rc=0' -- false";          has 'expect: the status of the command' FAIL "$out"
verdicts "expect a 'zzz' -- echo abc zzz";    has 'expect: the output' PASS "$out"
verdicts "expect a 'false' -- false";         has 'expect: the command itself does not count' FAIL "$out"
verdicts "expect a '!b' -- echo abc";         has 'expect: must not be there' FAIL "$out"
verdicts "expect a '!x' -- echo abc";         has 'expect: is not there' PASS "$out"
verdicts "soft_expect a 'x' -- echo abc";     has 'soft_expect' 'WARN a' "$out"; has 'soft_expect, counted' 'fail=0 warn=1' "$out"
verdicts 'check a false';                     has 'check' 'FAIL a' "$out"
in_sub bash -c '. tests/vm/lib.sh; sleep() { :; }; wait_for 0 false'; is 'wait_for: not in time' 1 "$rc"
in_sub bash -c '. tests/vm/lib.sh; systemctl() { echo activating; }; is_down x'; is 'is_down: activating is not down' 1 "$rc"
in_sub bash -c '. tests/vm/lib.sh; systemctl() { echo inactive; }; is_down x'; is 'is_down' 0 "$rc"

# --- make install-files, check-installed ---
make() { command make --no-print-directory -s VERSION=1.2.3 "$@"; }
unset MAKEFLAGS MFLAGS MAKELEVEL
d=$t/root
in_sub make "DESTDIR=$d" install-files; is 'install-files: status' 0 "$rc"
is 'install-files: the files and their modes' "440 etc/sudoers.d/50-nslanes
644 etc/nslanes/nslanes.conf
644 etc/systemd/system/nslanes-proxy@.service
644 etc/systemd/system/nslanes-proxy@.socket
644 etc/systemd/system/nslanes@.service
644 etc/sysusers.d/nslanes.conf
644 etc/tmpfiles.d/nslanes.conf
644 usr/local/share/bash-completion/completions/nslanes
644 usr/local/share/man/man1/nslanes.1
644 usr/local/share/zsh/site-functions/_nslanes
755 usr/local/bin/nslanes
755 usr/local/libexec/nslanes-helper" "$(cd "$d" && find . -type f -printf '%m %P\n' | sort)"
is 'install-files: the directory with the keys' 700 "$(stat -c %a "$d/etc/nslanes/tunnels")"
is 'install-files: nothing is left to fill in' '' "$(grep -rlE '@(VERSION|LIBEXECDIR|HELPER)@' "$d")"
is 'install-files: the versions' "VERSION='1.2.3'|VERSION='1.2.3'" "$(grep -h '^VERSION=' "$d/usr/local/bin/nslanes" "$d/usr/local/libexec/nslanes-helper" | paste -sd'|')"
# the helper is root's: its first line must keep the caller's functions and variables out
is 'the first line of the helper' '#!/bin/bash -p' "$(head -n 1 "$d/usr/local/libexec/nslanes-helper")"
# what the group may do without a password: these and nothing else
is 'sudoers: the subcommands of the group' 'run * start * stop * enable * disable * proxy-on * proxy-off * list selftest --version' \
    "$(sed -n '/^%nslanes/,$p' "$d/etc/sudoers.d/50-nslanes" | tr -d '\\\n' | sed 's/.*NOPASSWD://' | tr ',' '\n' | sed 's|^ *[^ ]*/nslanes-helper ||' | xargs -d '\n')"
echo 'EXCLUSIVE="mine"' >"$d/etc/nslanes/nslanes.conf"
in_sub make "DESTDIR=$d" install-files; is 'installed again: status' 0 "$rc"
is 'installed again: the settings stay' 'EXCLUSIVE="mine"' "$(<"$d/etc/nslanes/nslanes.conf")"
in_sub make "DESTDIR=$t/usr" PREFIX=/usr LIBEXECDIR=/usr/lib/nslanes install-files
[[ $rc == 0 && -e $t/usr/usr/lib/systemd/system/nslanes@.service && -e $t/usr/usr/lib/nslanes/nslanes-helper ]] || complain "install-files for a package: $out"
has 'for a package: sudoers' '/usr/lib/nslanes/nslanes-helper run' "$(cat "$t/usr/etc/sudoers.d/50-nslanes")"
# check-installed with everything in directories of the test
installed() {
    in_sub make "PREFIX=$t/i/usr" "SYSTEMDUNITDIR=$t/i/units" "SYSUSERSDIR=$t/i/sysusers" "TMPFILESDIR=$t/i/tmpfiles" "SUDOERSDIR=$t/i/sudoers" "$@"
}
installed install-files "DESTDIR=$t/stage"; is 'staged: status' 0 "$rc"
mkdir "$t/i"; cp -a "$t/stage$t/i/." "$t/i/"
installed check-installed; is 'check-installed: the same' '0|' "$rc|$out"
echo x >>"$t/i/usr/bin/nslanes"; rm "$t/i/units/nslanes@.service"
installed check-installed; is 'check-installed: status' 2 "$rc"
has 'check-installed: another one' "differs: $t/i/usr/bin/nslanes" "$out"; has 'check-installed: missing' "missing: $t/i/units/nslanes@.service" "$out"

(( bad )) || echo "tools ok"
exit "$bad"
