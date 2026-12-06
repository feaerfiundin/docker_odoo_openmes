#!/usr/bin/env bash
# import_apps.sh — copia i moduli Odoo scompattati da una cartella sorgente in
# repos_apps, verifica la copia e cancella l'originale solo se la copia è identica.
#
# Questo file contiene solo l'interfaccia a riga di comando; la logica è in
# lib/import_apps.sh. Per l'uso: import_apps.sh -h
set -euo pipefail

SCRIPT_DIR="$(dirname "$(realpath "$0")")"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/import_apps.sh
source "$SCRIPT_DIR/lib/import_apps.sh"

SRC="$IMPORT_SRC_DEFAULT"
DST="/home/odoo/addons/repos_apps"
OWNER="odoo"
DRY=0

#######################################
# Stampa l'aiuto.
#######################################
usage() {
    cat <<'EOF'
import_apps.sh — copia i moduli Odoo scompattati da una cartella sorgente in repos_apps,
verifica la copia e cancella l'originale solo se la copia è identica.

  sudo ./import_apps.sh                  usa i default
  sudo ./import_apps.sh -n               simulazione: mostra cosa farebbe, non tocca nulla
  sudo ./import_apps.sh -s SRC -d DST    cartelle personalizzate

Regole:
 - si copia solo una cartella che contiene __manifest__.py (un modulo Odoo)
 - se in DST esiste già una cartella con lo stesso nome non si sovrascrive: la sorgente resta
EOF
}

#######################################
# Legge le opzioni -s, -d, -n e -h e aggiorna SRC, DST e DRY.
# Argomenti:
#   $@ - opzioni della riga di comando
# Esce:
#   con codice 0 dopo -h, con codice 1 se un'opzione non è valida
#######################################
parse_options() {
    local opt OPTIND=1
    while getopts ":s:d:nh" opt; do
        case "$opt" in
            s) SRC="$OPTARG" ;;
            d) DST="$OPTARG" ;;
            n) DRY=1 ;;
            h) usage; exit 0 ;;
            :) die "manca il valore per -$OPTARG" ;;
            *) die "opzione sconosciuta: -$OPTARG" ;;
        esac
    done
}

#######################################
# Punto d'ingresso: opzioni, controlli preliminari, importazione.
# Argomenti:
#   $@ - opzioni della riga di comando
#######################################
main() {
    parse_options "$@"
    require_root
    [ -d "$SRC" ] || die "cartella sorgente non trovata: $SRC"
    user_exists "$OWNER" || die "utente '$OWNER' non trovato"

    SRC="$(realpath "$SRC")"
    DST="$(realpath -m "$DST")"
    cd /

    import_all || exit 1
}

main "$@"
