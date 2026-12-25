#!/bin/bash
# SPDX-License-Identifier: MIT
# tab.sh – what the completions offer: in zsh really with Tab, in a tmux of its own; the bash one is called directly.
# With the made-up tunnels of tests/menu/world.sh, without root.
set -uo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
for c in tmux zsh; do command -v "$c" >/dev/null || { echo "tab.sh: $c is missing" >&2; exit 1; }; done
T=$(mktemp -d "${TMPDIR:-/tmp}/nslanes-tab.XXXXXX")
tm() { env -u TMUX TMUX_TMPDIR="$T" tmux -L "nslanes-tab-$$" -f /dev/null "$@"; }
trap 'tm kill-server 2>/dev/null; rm -rf "${T:?}"' EXIT
trap 'exit 1' HUP INT TERM
# shellcheck source=tests/menu/world.sh
. "$here/tests/menu/world.sh"
world "$here"
tunnel home conf; tunnel proton ovpn; tunnel cable link
echo active >"$T/active/home"
bad=0
complain() { bad=1; echo "tab.sh: $*" >&2; }

# --- zsh ---
cat >"$T/home/.zshrc" <<Z
fpath=('$here/completions' \$fpath); autoload -Uz compinit; compinit -u -d '$T/dump'
PS1='> '; unsetopt beep; LISTMAX=0
Z
tm new-session -d -x 120 -y 40 "$(declare -f nslanes_env); T=$(printf %q "$T"); nslanes_env zsh -d -i"
screen=''
shows() { local i; for (( i = 0; i < 50; i++ )); do screen=$(tm capture-pane -p); [[ $screen == *"$1"* ]] && return; sleep 0.1; done; return 1; }
# tab LINE WANTED… – LINE, then Tab: all of it is on the screen
tab() {
    local line=$1 want; shift
    tm send-keys C-c; tm send-keys C-l; sleep 0.1
    tm send-keys -l -- "$line"; sleep 0.1; tm send-keys Tab
    for want; do shows "$want" || complain "zsh, '$line' and Tab: no '$want' in:"$'\n'"$screen"; done
}
shows '>' || complain "zsh does not start"
tab 'nslanes ' home proton cable 'up, on demand'
tab 'nslanes pr' '> nslanes proton'
tab 'nslanes --st' --status --start --stop
tab 'nslanes --start h' '> nslanes --start home'
tab 'nslanes --stop -y h' '> nslanes --stop -y home'
tab 'nslanes --stop -' '> nslanes --stop -y'
tab 'nslanes --permanent home ' '> nslanes --permanent home o'
tm send-keys Tab    # the first one only writes what they have in common
shows 'up now and after every boot' || complain "zsh: --permanent TUNNEL does not offer on and off"
tab 'nslanes --proxy home of' '> nslanes --proxy home off'
tab 'nslanes --port ' '> nslanes --port cable'
tab 'nslanes --port cable ' keep share
tab 'nslanes -4 h' '> nslanes -4 home'
tab 'nslanes home firef' '> nslanes home firefox'
# every option of nslanes --help that begins with --
tab 'nslanes --' --help
sleep 0.2; screen=$(tm capture-pane -p)
for o in $(nslanes_env "$T/bin/nslanes" --help | grep -oE '^  nslanes --[a-z]+' | cut -d' ' -f4 | sort -u); do
    [[ $screen == *"$o"* ]] || complain "zsh does not offer $o"
done

# --- bash ---
# reply WORD… – what is offered for the last word, sorted
reply() {
    # shellcheck disable=SC2016    # expanded inside
    nslanes_env bash -c '. "$0"; COMP_WORDS=("$@") COMP_CWORD=$(( $# - 1 )); _nslanes; printf "%s\n" "${COMPREPLY[@]}" | sort | xargs' \
        "$here/completions/nslanes.bash" "$@" 2>&1
}
offers() { local want=$1 got; shift; got=$(reply "$@"); [[ $got == "$want" ]] || complain "bash, $*: '$got' instead of '$want'"; }
offers 'cable home proton' nslanes ''
offers proton nslanes p
offers '--start --status --stop' nslanes --st
offers home nslanes --start h
offers '-y' nslanes --stop -
offers home nslanes --stop -y h
offers 'off on' nslanes --permanent home ''
offers off nslanes --proxy home of
offers cable nslanes --port ''
offers 'keep share' nslanes --port cable ''
offers home nslanes -4 h
offers '' nslanes --status ''
[[ " $(reply nslanes home firef) " == *' firefox '* ]] || complain "bash: no command after the tunnel"

(( bad )) || echo "completions ok"
exit "$bad"
