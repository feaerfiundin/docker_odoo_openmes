#!/usr/bin/env bash
# tune_odoo.sh — legge le caratteristiche della macchina (CPU, RAM, memoria
# degli altri container, memoria dinamica) e calcola i parametri di processo di
# odoo.conf: workers, max_cron_threads, limiti di tempo, di richieste e di
# memoria, db_maxconn e db_maxconn_gevent, canali di queue_job; e di
# conseguenza max_connections di PostgreSQL.
#
# Non modifica niente: mostra i valori. L'installazione (stack.sh, main.sh all)
# usa gli stessi calcoli per i parametri non impostati in stack.conf. Le regole
# sono descritte in lib/odoo_tuning.sh.
set -euo pipefail

STACK_ROOT="$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")" && pwd)"

# shellcheck source=lib/common.sh
source "$STACK_ROOT/lib/common.sh"

#######################################
# Stampa l'aiuto.
# Argomenti:
#   $1 - percorso con cui è stato lanciato lo script
#######################################
usage() {
    cat <<EOF
Uso: $1 [opzioni]
  Mostra le caratteristiche della macchina e i parametri di Odoo calcolati.

  --mode test|prod      modalità da calcolare (default: STACK_MODE, da ambiente o stack.conf)
  --cpu N               simula N CPU
  --ram MB              simula MB di RAM (con memoria dinamica: la RAM minima garantita)
  --odoo-ram MB         RAM da destinare a Odoo, invece della stima
  --pg-max-conn N       max_connections di PostgreSQL fissato (db_maxconn si adegua)
  --env                 stampa solo righe VAR=valore, da copiare in /etc/stack/stack.conf
                        per fissare i valori (non verranno più ricalcolati)
  --conf                stampa solo le righe di odoo.conf
  -h, --help            questo aiuto

  Senza sudo non legge /etc/stack/stack.conf; Docker serve solo per misurare la
  memoria usata dagli altri container (senza, la riserva è metà della RAM).

Esempi
  $1                                   valori per questa VM, nella modalità configurata
  $1 --mode prod                       come sarebbero in produzione
  $1 --mode prod --cpu 4 --ram 16384   per una VM da 4 CPU e 16 GB
EOF
}

#######################################
# Legge le opzioni e lancia il calcolo.
# Argomenti:
#   $@ - opzioni (vedi usage)
#######################################
main() {
    local output=report mode=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --mode)        mode="${2:?--mode richiede test o prod}"; shift ;;
            --cpu)         export ODOO_TUNE_CPU="${2:?--cpu richiede un numero}"; shift ;;
            --ram)         export ODOO_TUNE_RAM_MB="${2:?--ram richiede i MB}"; shift ;;
            --odoo-ram)    export ODOO_TUNE_ODOO_RAM_MB="${2:?--odoo-ram richiede i MB}"; shift ;;
            --pg-max-conn) export PG_MAX_CONNECTIONS="${2:?--pg-max-conn richiede un numero}"; shift ;;
            --env)         output=env ;;
            --conf)        output=conf ;;
            -h|--help|help) usage "$0"; return 0 ;;
            *) usage "$0" >&2; die "opzione sconosciuta: $1" ;;
        esac
        shift
    done
    [ -z "$mode" ] || export STACK_MODE="$mode"

    # shellcheck source=lib/stack/config.sh
    source "$STACK_ROOT/lib/stack/config.sh"
    # shellcheck source=lib/odoo_tuning.sh
    source "$STACK_ROOT/lib/odoo_tuning.sh"
    resolve_odoo_tuning
    case "$output" in
        env)  tune_print_env ;;
        conf) tune_print_conf ;;
        *)    tune_report; tune_warnings ;;
    esac
}

# Esegue main solo se lo script è lanciato, non se viene incluso con source.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
