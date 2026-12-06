#!/usr/bin/env bash
# main.sh — punto di entrata unico per stack.sh, git_repos.sh e import_apps.sh.
#
# Ogni script si può usare da solo tramite main.sh (stack, repos, apps) oppure
# tutti insieme con `all`, che esegue in un solo passaggio installazione dello
# stack, clone dei repository, importazione delle app e collegamento dei moduli.
# Gli script originali restano utilizzabili anche direttamente.
#
# Per l'uso: ./main.sh help
set -euo pipefail

STACK_ROOT="$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")" && pwd)"

# shellcheck source=lib/common.sh
source "$STACK_ROOT/lib/common.sh"
# shellcheck source=lib/stack/config.sh
source "$STACK_ROOT/lib/stack/config.sh"
# shellcheck source=lib/odoo_tuning.sh
source "$STACK_ROOT/lib/odoo_tuning.sh"
for _module in secrets security system postgres odoo addons openmes proxy control; do
    # shellcheck source=/dev/null
    source "$STACK_ROOT/lib/stack/$_module.sh"
done
unset _module
# shellcheck source=lib/git_repos.sh
source "$STACK_ROOT/lib/git_repos.sh"
# shellcheck source=lib/import_apps.sh
source "$STACK_ROOT/lib/import_apps.sh"

# Globali richieste da lib/git_repos.sh e lib/import_apps.sh. Tutti i file
# appartengono all'utente odoo, lo stesso usato dallo stack.
OWNER="$ODOO_USER"
SELF="$STACK_ROOT/git_repos.sh"            # percorso scritto nel cron da `repos install`
CRON_FILE="${CRON_FILE:-/etc/cron.d/git-repos-update}"
LOG_FILE="${LOG_FILE:-/var/log/git_repos.log}"
LOCK_FILE="${LOCK_FILE:-/run/git_repos.lock}"

#######################################
# Stampa l'aiuto generale.
# Argomenti:
#   $1 - percorso con cui è stato lanciato lo script
#######################################
usage() {
    cat <<EOF
Uso: sudo $1 <gruppo> [argomenti]

Tutto insieme
  all [-f repos.txt] [-s SRC] [-m modules.txt] [-n]
                                installa lo stack, clona i repository, importa le app
                                e collega i moduli, in quest'ordine
      -f repos.txt              repository da clonare (default: $STACK_ROOT/repos.txt)
      -s SRC                    cartella delle app scompattate (default: $IMPORT_SRC_DEFAULT);
                                se non esiste, l'importazione viene saltata
      -m modules.txt            copia questo file in $ODOO_LIST prima del sync
                                (la lista precedente viene salvata con data e ora)
      -n                        non clonare i repository né importare le app: solo stack

Script singoli (stessi argomenti dello script originale)
  stack <comando>               come stack.sh:      install | addon … | status | down | check
  repos <comando> [opzioni]     come git_repos.sh:  clone | update | install  (-f, -d, -auto)
  apps  [opzioni]               come import_apps.sh: -s SRC -d DST -n

Controllo
  check                         verifica di sicurezza dell'installazione (come stack.sh check)
  tune [opzioni]                parametri di Odoo calcolati da CPU e RAM (come tune_odoo.sh:
                                --mode prod, --cpu N, --ram MB, --env, --conf; non serve sudo)

Modalità: STACK_MODE=test (default) oppure prod, da ambiente o da /etc/stack/stack.conf
(esempio: stack.conf.example). In prod servono ODOO_DOMAIN, OPENMES_DOMAIN e ACME_EMAIL;
le password vengono generate in /etc/stack/secrets.env.

Esempi
  sudo $1 all -m modules.txt
  sudo STACK_MODE=prod $1 all -m modules.txt    (meglio: STACK_MODE=prod in /etc/stack/stack.conf)
  sudo $1 repos update -f repos.txt
  sudo $1 apps -n
  sudo $1 stack addon sync

Aiuto dei singoli script: $1 stack help · $1 repos -h · $1 apps -h
EOF
}

#######################################
# Sostituisce la lista dei moduli sulla VM con un file indicato dall'utente.
# Se la lista esiste e ha un contenuto diverso, la conserva con data e ora
# nel nome (modules.txt.AAAAMMGG-HHMMSS).
# Globali:
#   ODOO_LIST, ODOO_USER
# Argomenti:
#   $1 - file da installare come modules.txt
#######################################
install_module_list() {
    local src="$1" backup
    if [ -f "$ODOO_LIST" ] && ! cmp -s "$src" "$ODOO_LIST"; then
        backup="$ODOO_LIST.$(date +%Y%m%d-%H%M%S)"
        cp -a "$ODOO_LIST" "$backup"
        warn "lista precedente salvata in $backup"
    fi
    install -m 644 -o "$ODOO_USER" -g "$ODOO_USER" "$src" "$ODOO_LIST"
    ok "lista moduli: $src → $ODOO_LIST"
}

#######################################
# Fase repository di `all`: clona in repos_git i repository mancanti.
# Un repository che non si riesce a clonare non ferma l'installazione;
# un errore nel file della lista invece sì.
# Globali:
#   ODOO_REPOS_GIT, LOCK_FILE
# Argomenti:
#   $1 - percorso di repos.txt
#######################################
all_repos() {
    local file="$1"
    step "Repository git da $file"
    acquire_lock "$LOCK_FILE"
    run_list clone "$file" "$ODOO_REPOS_GIT" \
        || warn "alcuni repository non sono stati clonati: controlla i messaggi sopra"
}

#######################################
# Fase app di `all`: importa in repos_apps i moduli scompattati in SRC.
# Se SRC non esiste la fase viene saltata; un modulo non importato non ferma
# l'installazione.
# Globali:
#   SRC, DST, DRY (letti da import_all)
# Argomenti:
#   $1 - cartella sorgente
#######################################
all_apps() {
    SRC="$1" DST="$ODOO_REPOS_APPS" DRY=0
    step "App scompattate da $SRC"
    if [ ! -d "$SRC" ]; then
        warn "cartella $SRC non trovata: importazione saltata"
        return 0
    fi
    SRC="$(realpath "$SRC")"
    import_all || warn "alcuni moduli non sono stati importati: controlla i messaggi sopra"
}

#######################################
# `all`: installa o aggiorna tutto in un solo passaggio. Ordine:
#   1. host, utente odoo, rete, PostgreSQL, repository OCA
#   2. repository di repos.txt in repos_git
#   3. app scompattate in repos_apps
#   4. Odoo, lista dei moduli e sync (una sola volta, con tutti i moduli presenti)
#   5. OpenMES, Caddy (solo prod), riepilogo e verifica di sicurezza (solo prod)
# Ripetibile come `stack install`.
# Argomenti:
#   $1  - percorso con cui è stato lanciato lo script (per il riepilogo)
#   $2… - opzioni: -f repos.txt, -s SRC, -m modules.txt, -n
#######################################
run_all() {
    local self="$1"; shift
    local repos_file="$STACK_ROOT/repos.txt" apps_src="$IMPORT_SRC_DEFAULT" modules="" only_stack=0
    local opt OPTIND=1
    while getopts ":f:s:m:nh" opt; do
        case "$opt" in
            f) repos_file="$OPTARG" ;;
            s) apps_src="$OPTARG" ;;
            m) modules="$OPTARG" ;;
            n) only_stack=1 ;;
            h) usage "$self"; return 0 ;;
            :) die "manca il valore per -$OPTARG" ;;
            *) die "opzione sconosciuta: -$OPTARG" ;;
        esac
    done
    shift $((OPTIND - 1))
    [ $# -eq 0 ] || die "all: argomento inatteso '$1'"

    require_root
    # Controlli sui file prima di iniziare, per non fermarsi a metà installazione.
    if [ "$only_stack" -eq 0 ]; then
        [ -f "$repos_file" ] || die "file non trovato: $repos_file (usa -f oppure -n)"
        repos_file="$(realpath "$repos_file")"
        parse_list "$repos_file" >/dev/null
    fi
    if [ -n "$modules" ]; then
        [ -f "$modules" ] || die "file non trovato: $modules"
        modules="$(realpath "$modules")"
    fi

    stack_preflight
    install_base
    load_secrets
    setup_odoo_user
    ensure_network
    setup_postgres
    setup_oca_repos
    if [ "$only_stack" -eq 0 ]; then
        all_repos "$repos_file"
        all_apps "$apps_src"
    fi
    setup_odoo
    [ -z "$modules" ] || install_module_list "$modules"
    sync_addons
    setup_openmes
    setup_proxy
    stack_finish "$self"
}

#######################################
# Punto d'ingresso: smista il gruppo di comandi. I gruppi stack, repos e
# apps passano gli argomenti allo script originale, così il comportamento
# resta identico a quello dell'uso diretto.
# Argomenti:
#   $1  - gruppo: all | stack | repos | apps | check | tune | help
#   $2… - argomenti del gruppo
#######################################
main() {
    local group="${1:-help}"
    shift || true
    case "$group" in
        all)   run_all "$0" "$@" ;;
        stack) exec "$STACK_ROOT/stack.sh" "$@" ;;
        repos) exec "$STACK_ROOT/git_repos.sh" "$@" ;;
        apps)  exec "$STACK_ROOT/import_apps.sh" "$@" ;;
        check) require_root; security_check ;;
        tune)  exec "$STACK_ROOT/tune_odoo.sh" "$@" ;;
        help|-h|--help) usage "$0" ;;
        *) usage "$0"; exit 1 ;;
    esac
}

# Esegue main solo se lo script è lanciato, non se viene incluso con source.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
