# SPDX-License-Identifier: MIT
# bash completion for nslanes: the options, the tunnel name, then the command and its own arguments

_nslanes() {
    local cur=${COMP_WORDS[COMP_CWORD]} i=1
    if [[ ${COMP_WORDS[1]-} == --proxy ]]; then
        case $COMP_CWORD in
            2) mapfile -t COMPREPLY < <(compgen -W "$(nslanes --list 2>/dev/null)" -- "$cur") ;;
            3) mapfile -t COMPREPLY < <(compgen -W 'on off' -- "$cur") ;;
        esac
        return 0
    fi
    if [[ ${COMP_WORDS[1]-} == --port ]]; then
        case $COMP_CWORD in
            2) mapfile -t COMPREPLY < <(compgen -W "$(nslanes --port 2>/dev/null | cut -d' ' -f1)" -- "$cur") ;;
            3) mapfile -t COMPREPLY < <(compgen -W 'keep share' -- "$cur") ;;
        esac
        return 0
    fi
    while (( i < COMP_CWORD )) && [[ ${COMP_WORDS[i]} == -* ]]; do
        (( i++ ))
    done
    if (( COMP_CWORD == i )); then
        if [[ $cur == -* ]]; then
            local opts='-4 -6 --ipv4 --ipv6 --help'
            (( COMP_CWORD == 1 )) && opts+=' --proxy --port --list --version'
            mapfile -t COMPREPLY < <(compgen -W "$opts" -- "$cur")
        else
            mapfile -t COMPREPLY < <(compgen -W "$(nslanes --list 2>/dev/null)" -- "$cur")
        fi
    elif declare -F _command_offset >/dev/null; then
        _command_offset $(( i + 1 ))
    else
        mapfile -t COMPREPLY < <(compgen -c -- "$cur")
    fi
}
complete -F _nslanes nslanes
