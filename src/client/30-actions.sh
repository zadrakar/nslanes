# --- what can be done with a tunnel --------------------------------------------------------------------------
# do_… TUNNEL … – for the menu and for the options (--start …) alike: they ask, show that something is going on and
# report what came of it. Status 1: it was not done.
in_menu=''    # set while the menu runs

# report LEVEL TEXT – good, warn or bad: into the menu's messages, or printed
msgs=()
declare -A sign=([good]=$sign_ok [warn]=$sign_warn [bad]=$sign_bad)
report() {
    to_plain "$2"
    if [[ -n $in_menu ]]; then msgs+=("$1 ${sign[$1]} $plain")
    elif [[ $1 == good ]]; then echo "$plain"
    else echo "nslanes: $plain" >&2; fi
}

# confirm QUESTION [LIST END] – only y is a yes. Without a terminal nobody can answer: no. LIST (of programs) comes between
# QUESTION and END; the menu shortens it to one line.
confirm() {
    local answer=''
    if [[ -n $in_menu ]]; then menu_confirm "$@"; return; fi
    [[ -t 0 && -t 2 ]] || return 1
    read -rp "$1${2:-}${3:-} [y/N] " answer || true
    [[ ${answer,,} == @(y|yes) ]]
}

# progress TEXT, progress_end – what nslanes is waiting for: in the menu on the last line with the seconds, in a terminal
# one line when it takes longer than a second. Ctrl+C reaches the command nslanes waits for: in the menu it cancels just
# that (cancelled, set by the menu's trap), otherwise it ends nslanes too.
ticker='' cancelled=''
progress() {
    cancelled=''
    if [[ -n $in_menu ]]; then
        menu_ticker "$1" &
    else
        { [[ ! -t 2 ]] || { sleep 1; echo "nslanes: $1 …" >&2; }; } &
    fi
    ticker=$!
}
progress_end() {
    kill "$ticker" 2>/dev/null || true
    wait "$ticker" 2>/dev/null || true
    ticker=''
    [[ -z $in_menu ]] || drop_keys
}

# root_action TEXT COMMAND TUNNEL – through the helper; on failure the reason is in $err
err=''
root_action() {
    local out rc=0
    progress "$1"
    out=$(h "$2" "$3" 2>&1) || rc=$?
    progress_end
    if (( rc )); then
        err=${out##*$'\n'} err=${err#nslanes: }
        [[ $out != *$'\n'* ]] || report_warnings "${out%$'\n'*}"
        [[ -z $cancelled ]] || err="$3: cancelled"
        return 1
    fi
    report_warnings "$out"
}
# report_warnings OUTPUT – done, but there is something to know (another tunnel of its group went down, the proxy did not
# start)
report_warnings() {
    local line
    while IFS= read -r line; do
        [[ $line != nslanes:* || $line == *": starting "*… ]] || report warn "${line#nslanes: }"
    done <<<"$1"
}

# report_up TUNNEL TEXT – whether a tunnel that has just come up works: the server gets 5 s to answer
report_up() {
    local t=$1 end=$(( SECONDS + 6 )) more
    [[ -z $in_menu ]] || { load_state; tunnel_items "$t"; draw_menu "$t"; }
    progress "waiting for an answer in $t"
    while :; do
        load_state
        [[ -z $cancelled && ( ! -e $run_dir/health/$t || ${st_word[$t]} == @(starting|connecting) ) ]] || break
        (( SECONDS < end )) || break
        sleep 0.2
    done
    progress_end
    case ${st_level[$t]} in
        good) report good "$t is up$2" ;;
        warn) # in the menu its screen says more
              [[ -n $in_menu ]] && more='' || more=": ${st_detail[$t]}"
              report warn "$t is up$2, but has no connection yet$more" ;;
        *)    report bad "$t is ${st_word[$t]}: ${st_detail[$t]}"; return 1 ;;
    esac
}

do_start() {
    local text=" until you stop it"
    load_state
    [[ ${st_mode[$1]} != permanent ]] || text=" (permanent: it also starts at every boot)"
    root_action "starting $1 (Ctrl+C cancels)" start "$1" || { report bad "$err"; return 1; }
    report_up "$1" "$text"
}

# do_stop TUNNEL [yes] – its programs end first: without a network they would only hang, or ask for names outside
do_stop() {
    local t=$1 yes=${2:-} text
    load_state
    if [[ $(ip netns identify $$ 2>/dev/null) == "$t" ]]; then
        report bad "this runs inside $t itself – stop it from outside the tunnel"
        return 1
    fi
    if [[ -n ${st_progs[$t]:-} && -z $yes ]]; then
        if [[ -z $in_menu && ! ( -t 0 && -t 2 ) ]]; then
            report bad "in $t runs: ${st_progs[$t]} – to end that too: nslanes --stop -y $t"
            return 1
        fi
        confirm "Stop $t? This ends " "${st_progs[$t]}" . || return 1
    fi
    [[ -z ${st_progs[$t]:-} ]] || end_programs "$t" "$yes" || return 1
    root_action "stopping $t" stop "$t" || { report bad "$err"; return 1; }
    text="$t is down"
    [[ ${st_mode[$t]} != permanent ]] || text+=", it starts again at boot"
    [[ -z ${st_port[$t]:-} ]] || text+=" (its proxy is paused: $([[ -n $in_menu ]] && echo Start || echo "nslanes --start $t") resumes it)"
    report good "$text"
}

# end_programs TUNNEL [yes] – TERM to everything of yours in the tunnel; what has not ended after 10 s is killed when you
# say so
end_programs() {
    local t=$1 yes=${2:-} pid comm left=1 i
    progress "ending ${st_progs[$t]}"
    for pid in $(pids_in "$t"); do
        kill -TERM "$pid" 2>/dev/null || continue
        # an interactive shell ignores TERM
        { comm=$(<"/proc/$pid/comm"); } 2>/dev/null || continue
        [[ $comm != @(bash|zsh|fish|sh|dash|ksh|tcsh) ]] || kill -HUP "$pid" 2>/dev/null || true
    done
    for (( i = 0; i < 50 && left; i++ )); do
        sleep 0.2
        [[ -z $cancelled ]] || break
        [[ -n $(pids_in "$t") ]] || left=0
    done
    progress_end
    (( left )) || return 0
    load_state
    [[ -n ${st_progs[$t]:-} ]] || return 0
    if [[ -n $yes ]] || confirm "Still running: " "${st_progs[$t]}" ". Kill?"; then
        for pid in $(pids_in "$t"); do kill -KILL "$pid" 2>/dev/null || true; done
        sleep 0.3
        return 0
    fi
    report bad "$t stays up, still running in it: ${st_progs[$t]}"
    return 1
}

do_permanent() {    # do_permanent TUNNEL on|off
    if [[ $2 == on ]]; then
        root_action "starting $1 (Ctrl+C cancels)" enable "$1" || { report bad "$err"; return 1; }
        report_up "$1" " and starts at every boot"
    else
        root_action "changing $1" disable "$1" || { report bad "$err"; return 1; }
        load_state
        if [[ ${st_unit[$1]} == active ]]; then report good "$1 no longer starts at boot; it stays up until you stop it"
        else report good "$1 no longer starts at boot"; fi
    fi
}

do_proxy() {    # do_proxy TUNNEL on|off
    if [[ $2 == on ]]; then
        root_action "switching the proxy on" proxy-on "$1" || { report bad "$err"; return 1; }
        report good "proxy for $1: socks5h://127.0.0.1:$(proxy_port "$1")"
    else
        load_state
        [[ -z $in_menu || ${st_proxy[$1]:-} != 'in use' ]] || confirm "The proxy of $1 is in use. Switch it off?" || return 1
        root_action "switching the proxy off" proxy-off "$1" || { report bad "$err"; return 1; }
        report good "proxy for $1 is off$([[ ${st_proxy[$1]:-} != 'in use' ]] || echo ", connections through it were cut")"
    fi
}
