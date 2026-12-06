#!/usr/bin/env bash
# git_repos.sh — clona e aggiorna repository git a profondità 1 (single-branch).
#
# Questo file contiene solo l'interfaccia a riga di comando; la logica è in
# lib/git_repos.sh. Per l'uso: git_repos.sh -h
set -euo pipefail

SELF="$(realpath "$0")"
SCRIPT_DIR="$(dirname "$SELF")"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/git_repos.sh
source "$SCRIPT_DIR/lib/git_repos.sh"

DEST_DEFAULT=/home/odoo/addons/repos_git
OWNER="${OWNER:-odoo}"
CRON_FILE="${CRON_FILE:-/etc/cron.d/git-repos-update}"
LOG_FILE="${LOG_FILE:-/var/log/git_repos.log}"
LOCK_FILE="${LOCK_FILE:-/run/git_repos.lock}"

#######################################
# Stampa l'aiuto e termina.
# Argomenti:
#   $1 - codice di uscita (default 1)
#######################################
usage() {
    cat <<'EOF'
git_repos.sh — clona e aggiorna repository git a profondità 1 (single-branch).

  git_repos.sh clone   -f repos.txt [-d DIR]     clona i mancanti; rifà il clone se branch/origine sono cambiati
  git_repos.sh update  -f repos.txt [-d DIR]     aggiorna quelli già presenti (fetch --depth 1 + reset)
  git_repos.sh install -f repos.txt [-d DIR] [-auto yes|no]
                                                 -auto yes: installa il cron settimanale (domenica 03:00)
                                                 -auto no (o omesso): nessun cron, uso manuale

Formato di repos.txt, una riga per repository:
  owner/repo  branch          es. OCA/web 18.0
  URL         branch          es. https://github.com/OCA/server-tools.git 18.0
  # le righe che iniziano con # (o con un commento dopo il branch) sono ignorate
EOF
    exit "${1:-1}"
}

#######################################
# Legge le opzioni -f, -d, -auto e -h e imposta le variabili globali
# FILE, DEST e AUTO. "-auto" è un'opzione lunga per l'utente: viene
# convertita in "-a" prima di passare gli argomenti a getopts.
# Argomenti:
#   $@ - opzioni dopo il comando
# Esce:
#   con codice 1 se un'opzione è sconosciuta, senza valore o non valida
#######################################
parse_options() {
    local norm=() x opt OPTIND=1
    for x in "$@"; do
        if [ "$x" = "-auto" ]; then norm+=("-a"); else norm+=("$x"); fi
    done

    FILE="" DEST="$DEST_DEFAULT" AUTO="no"
    while getopts ":f:d:a:h" opt "${norm[@]}"; do
        case "$opt" in
            f) FILE="$OPTARG" ;;
            d) DEST="$OPTARG" ;;
            a) AUTO="$OPTARG" ;;
            h) usage 0 ;;
            :) die "manca il valore per -$OPTARG" ;;
            *) die "opzione sconosciuta: -$OPTARG" ;;
        esac
    done
    case "$AUTO" in yes|no) ;; *) die "-auto accetta solo yes o no" ;; esac
    [ -n "$FILE" ] || die "manca -f <repos.txt>"
    FILE="$(realpath "$FILE")"
    DEST="$(realpath -m "$DEST")"
}

#######################################
# Punto d'ingresso: legge comando e opzioni, prende il lock ed esegue.
# Argomenti:
#   $1  - comando: clone | update | install | help
#   $2… - opzioni
#######################################
main() {
    local cmd="${1:-}"
    [ -n "$cmd" ] || usage 1
    shift
    case "$cmd" in -h|--help|help) usage 0 ;; esac

    parse_options "$@"
    cd /
    acquire_lock "$LOCK_FILE"

    case "$cmd" in
        clone)   run_list clone "$FILE" "$DEST" ;;
        update)  run_list update "$FILE" "$DEST" ;;
        install) run_install "$AUTO" "$FILE" "$DEST" ;;
        *) usage 1 ;;
    esac
}

main "$@"
