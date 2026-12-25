#!/bin/bash
# SPDX-License-Identifier: MIT
# sanitise.sh – what nslanes-helper makes of an OpenVPN configuration (ovpn_sanitise), without root and OpenVPN: what is
# taken, left out and refused, and for every result that OpenVPN could read nothing from it but allowed directives.
# shellcheck disable=SC1003,SC2034,SC2154,SC2317,SC2329    # variables of the helper, which is read below
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
t=$(mktemp -d) && trap 'rm -rf "$t"' EXIT
mkdir -p "$t/conf" "$t/run/ovpn"
# the helper's functions, everything up to its main part
# shellcheck source=/dev/null
for part in src/helper/[0-8]*.sh; do . "$part"; done
set +e
conf_dir=$t/conf run_dir=$t/run ovpn_dir=$t/run/ovpn
prepare_run_dir() { :; }
bad=0
complain() { echo "sanitise.sh: $*" >&2; bad=1; }

# run TEXT – status, $out (the copy) and $msg (what was said)
run() {
    : >"$ovpn_dir/x.conf"    # nothing yet; a refused configuration leaves it empty
    printf '%s\n' "$1" >"$conf_dir/x.ovpn"
    msg=$( (ovpn_sanitise x) 2>&1); rc=$?
    out=$(cat "$ovpn_dir/x.conf" 2>/dev/null)
    (( rc )) || safe
}
# safe – the copy read as OpenVPN does: short lines, blocks of allowed names with nothing but key material, and
# outside them only allowed directives
safe() {
    local line tag='' word
    [[ -n $out ]] || return 0    # nothing in it was taken
    while IFS= read -r line; do
        (( ${#line} < 200 )) || complain "a line of ${#line} characters in the copy of: $msg"
        if [[ -n $tag ]]; then
            [[ $line != "</$tag>" ]] || { tag=''; continue; }
            [[ $line =~ ^-----(BEGIN|END)\ [A-Za-z0-9\ -]+-----$ || $line =~ ^[A-Za-z0-9+/=]+$ ]] || complain "in <$tag>: $line"
            continue
        fi
        if [[ $line =~ ^\<(.*)\>$ ]]; then
            tag=${BASH_REMATCH[1]}
            [[ -n ${ovpn_blocks[$tag]:-} ]] || complain "the block <$tag> was let through"
            continue
        fi
        word=${line%% *}
        [[ -n ${ovpn_keep[$word]:-} || $word == @(remote|proto|verb|auth-user-pass) ]] || complain "let through: $line"
    done <<<"$out"
    [[ -z $tag ]] || complain "the block <$tag> does not end in the copy"
}
takes()   { run "$2"; (( rc == 0 )) && [[ $out == *"$3"* ]] || complain "$1: expected '$3', got rc=$rc $msg / $out"; }
without() { run "$2"; (( rc == 0 )) && [[ $out != *"$3"* ]] || complain "$1: '$3' must not be there, rc=$rc $msg"; }
refuses() { run "$2"; (( rc == 125 )) && [[ $msg == *"$3"* && -z $out ]] || complain "$1: expected a refusal with '$3', got rc=$rc $msg"; }

nl=$'\n' pem="-----BEGIN CERTIFICATE-----${nl}QUJD+/=${nl}-----END CERTIFICATE-----"
base="client${nl}remote vpn.example 1194 udp"
takes 'a plain configuration' "$base" "$base"
takes 'Windows line ends' "client"$'\r'"${nl}remote a 1"$'\r' "client${nl}remote a 1"
takes 'dashes' "--client${nl}--remote a 1" "client${nl}remote a 1"
takes 'a comment after remote' "client${nl}remote a.b 1194 udp   # main one" "remote a.b 1194 udp"
takes 'a comment after proto' "$base${nl}proto udp ; x" "proto udp"
takes 'verb is at most 4' "$base${nl}verb 11 # all" 'verb 4'
takes 'verb is at least 1' "$base${nl}verb 0" 'verb 1'
refuses 'verb is a number' "$base${nl}verb x" 'verb x'
takes 'a certificate' "$base${nl}<ca>${nl}$pem${nl}</ca>" "<ca>${nl}$pem${nl}</ca>"
readable="Certificate:${nl}    Data:${nl}        Serial Number: 1${nl}        X509v3 extensions: up /bin/false${nl}"
takes 'a certificate with its readable copy' "$base${nl}<cert>${nl}$readable$pem${nl}</cert>" "<cert>${nl}$pem${nl}</cert>"
takes 'two certificates with text between them' "$base${nl}<ca>${nl}$pem${nl}subject=x${nl}$pem${nl}</ca>" "<ca>${nl}$pem${nl}$pem${nl}</ca>"
takes 'spaces around the PEM lines' "$base${nl}<ca>${nl}  -----BEGIN CERTIFICATE----- ${nl}  QUJD ${nl} -----END CERTIFICATE-----  ${nl}</ca>" "<ca>${nl}-----BEGIN CERTIFICATE-----${nl}QUJD${nl}-----END CERTIFICATE-----${nl}</ca>"
refuses 'a PEM line that is not one' "$base${nl}<ca>${nl}$pem${nl}x-----BEGIN CERTIFICATE-----${nl}QUJD${nl}</ca>" 'unexpected content'
refuses 'a block without PEM data' "$base${nl}<ca>${nl}QUJD${nl}</ca>" 'no PEM data'
takes 'pkcs12 is base64 alone' "$base${nl}<pkcs12>${nl}QUJD${nl}</pkcs12>" "<pkcs12>${nl}QUJD${nl}</pkcs12>"
refuses 'text in pkcs12' "$base${nl}<pkcs12>${nl}up /bin/false${nl}</pkcs12>" 'unexpected content'
refuses 'text inside a PEM part' "$base${nl}<ca>${nl}-----BEGIN CERTIFICATE-----${nl}up /bin/false${nl}-----END CERTIFICATE-----${nl}</ca>" 'unexpected content'
takes 'comments after the tags' "$base${nl}<ca> # mine${nl}$pem${nl}</ca> ; end${nl}verb 3" "<ca>${nl}$pem${nl}</ca>${nl}verb 3"
for d in '<KEY>' '"<key>"' '<key>#x' '<key> x' '<auth-user-pass'; do
    refuses "$d is no block" "$base${nl}$d${nl}SECRET/1${nl}</key>" 'not the beginning of a block'
    [[ $msg != *SECRET* ]] || complain "$d: a secret in the message: $msg"
done
run "$base${nl}<auth-user-pass> ; login${nl}fakeuser${nl}SECRET/1${nl}</auth-user-pass>${nl}SECRET/2 x"
[[ $msg != *@(SECRET|fakeuser)* && $msg == *'line 7'* ]] || complain "a secret in the message: $msg"
refuses 'a block without an end' "$base${nl}<ca>${nl}$pem" 'does not end'
refuses 'another end tag in a PEM part' "$base${nl}<ca>${nl}-----BEGIN X-----${nl}</cert>${nl}</ca>" 'unexpected content'
without 'another end tag around it' "$base${nl}<ca>${nl}</cert>${nl}up /bin/false${nl}$pem${nl}</ca>" '/bin/false'
without 'a long line in a block' "$base${nl}<ca>${nl}$(printf 'A%.0s' {1..254})</ca>up /bin/false${nl}$pem${nl}</ca>" '/bin/false'
refuses 'a long line' "$base${nl}cipher $(printf 'A%.0s' {1..254})" 'too long'
refuses 'control characters' "$base${nl}cipher A"$'\e'"[2J" 'control characters'
for d in 'up /bin/false' '--up /bin/false' '"up" /bin/false' "'up' /bin/false" 'u\p /bin/false' 'UP /bin/false' $'\tup /bin/false' \
    'down x' 'route-up x' 'plugin x.so' 'management 127.0.0.1 1' 'config /etc/shadow' 'setenv A b' 'setenv opt up /bin/false' \
    'script-security 3' 'tls-verify x' 'iproute x' 'dev tap0' 'user root' 'log /etc/passwd' 'writepid /etc/x' 'status /etc/x' \
    'daemon' 'chroot /' 'cd /' 'tmp-dir /' 'askpass /etc/shadow' 'mode server' 'server 10.0.0.0 255.0.0.0' 'dns-updown x' 'socks-proxy a 1' \
    'http-proxy a 1' 'local 0.0.0.0' 'lport 1' 'secret x' 'providers x' 'engine x' 'up'$'\r'' /bin/false'; do
    run "$base${nl}$d"
    [[ $rc == 0 && $out == "$base" ]] || [[ $rc == 125 && -z $out ]] || complain "$d: rc=$rc $out"
done
without 'a block that is not allowed' "$base${nl}<connection>${nl}remote evil 1${nl}</connection>" evil
for d in ca cert key tls-auth tls-crypt tls-crypt-v2 pkcs12 extra-certs crl-verify; do
    refuses "$d as a file" "$base${nl}$d /etc/nslanes/tunnels/other.auth" 'refers to a file'
done
refuses 'a server protocol' "$base${nl}proto tcp-server" 'not a client protocol'
refuses 'a server protocol in remote' "client${nl}remote a 1 tcp-server" 'client protocol'
refuses 'more in remote' "client${nl}remote a 1 udp x" 'not a server address'
refuses 'credentials missing' "$base${nl}auth-user-pass" 'user name and password'
: >"$t/conf/x.auth"
takes 'credentials only from TUNNEL.auth' "$base${nl}auth-user-pass /etc/shadow" "auth-user-pass $t/conf/x.auth"
[[ $msg != *'is not used'* ]] || complain "TUNNEL.auth is used, but: $msg"
run "$base"; [[ $msg == *'x.auth is not used'* ]] || complain "TUNNEL.auth is not used, and nobody says so: $msg"
rm -f "$t/run/ovpn/x.conf"; (umask 0; ovpn_sanitise x) 2>/dev/null; [[ $(stat -c %a "$t/run/ovpn/x.conf") == 600 ]] || complain "others can read the copy: $(stat -c %a "$t/run/ovpn/x.conf")"
without 'not the file it names' "$base${nl}auth-user-pass /etc/shadow" shadow

# random mixtures of pieces of the above: whatever comes out must be safe
pieces=('<ca>' '</ca>' '<cert>' '</cert>' '<key>' '</key>' '<connection>' '</connection>' '-----BEGIN CERTIFICATE-----'
    '-----END CERTIFICATE-----' '-----BEGIN </ca>-----' 'QUJD' 'up /bin/false' '--up x' 'client' 'remote a 1' 'verb 9' '# </ca>' ' </ca> ' '</ca> up x'
    '<ca> up x' $'\t<ca>' '<pkcs12>' '</pkcs12>' "$(printf 'B%.0s' {1..260})" 'remote "a' 'cipher \' '<ca' 'ca [inline]' '')
random() {    # random SEED RUNS
    local n k text
    RANDOM=$1
    for (( n = 0; n < $2; n++ )); do
        text=
        for (( k = RANDOM % 12 + 2; k; k-- )); do text+=${pieces[RANDOM % ${#pieces[@]}]}$nl; done
        run "$text"
        (( ! bad )) || { printf 'from:\n%s\n' "$text" >&2; return 1; }
    done
}
pids=()
for w in 1 2 3 4; do
    # each in files of its own
    ( mkdir -p "$t/$w/conf" "$t/$w/ovpn"; conf_dir=$t/$w/conf ovpn_dir=$t/$w/ovpn; random "$w" $(( ${SANITISE_RUNS:-1600} / 4 )) ) &
    pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" || bad=1; done
(( bad )) || echo "sanitiser ok"
exit "$bad"
