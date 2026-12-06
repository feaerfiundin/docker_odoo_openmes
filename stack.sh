#!/usr/bin/env bash
# stack.sh — ambiente di test centralizzato su Debian
#   PostgreSQL 17 (container condiviso, DB: odoo, openmes)
#   Odoo 18.0    (immagine derivata con le librerie Python dei moduli)
#   OpenMES      (build dal branch develop-it del fork feaerfiundin/OpenMes)
#
# Questo file contiene solo l'interfaccia a riga di comando. La logica è in
# lib/stack/*.sh, i file generati partono da templates/, il risolutore dei
# moduli è tools/resolve_addons.py.
#
# Credenziali di TEST:  odoo:odoo · openmes:openmes · postgres:postgres (superuser)
set -euo pipefail

STACK_ROOT="$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")" && pwd)"

# shellcheck source=lib/common.sh
source "$STACK_ROOT/lib/common.sh"
# shellcheck source=lib/stack/config.sh
source "$STACK_ROOT/lib/stack/config.sh"
for _module in system postgres odoo addons openmes control; do
    # shellcheck source=/dev/null
    source "$STACK_ROOT/lib/stack/$_module.sh"
done
unset _module

#######################################
# Stampa l'aiuto dei comandi.
# Argomenti:
#   $1 - percorso con cui è stato lanciato lo script
#######################################
usage() {
    cat <<EOF
Uso: sudo $1 <comando>
  install                      installa / aggiorna tutto (ripetibile)
  addon sync                   risolve modules.txt e dipendenze, collega, installa librerie Python
  addon list                   elenca moduli git, apps e attivi
  addon link <repo>/<modulo>   collega un modulo git
  addon unlink <modulo>        rimuove un link
  status                       stato container
  down                         ferma tutto (dati conservati)
EOF
}

#######################################
# `install`: installa o aggiorna l'intero stack, nell'ordine delle dipendenze.
# Ogni fase è ripetibile: dopo un errore basta rilanciare il comando.
# Argomenti:
#   $1 - percorso con cui è stato lanciato lo script (per il riepilogo)
#######################################
stack_install() {
    install_base
    setup_odoo_user
    ensure_network
    setup_postgres
    setup_oca_repos
    setup_odoo
    sync_addons
    setup_openmes
    stack_summary "$1"
}

#######################################
# Punto d'ingresso: smista il comando richiesto.
# Argomenti:
#   $1  - comando: install | addon | status | down
#   $2… - argomenti del comando
#######################################
main() {
    local cmd="${1:-help}"
    shift || true
    case "$cmd" in
        install) require_root; stack_install "$0" ;;
        addon)   require_root; addon_cmd "$@" ;;
        status)  require_root; stack_status ;;
        down)    require_root; stack_down ;;
        *)       usage "$0" ;;
    esac
}

# Esegue main solo se lo script è lanciato, non se viene incluso con source.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
