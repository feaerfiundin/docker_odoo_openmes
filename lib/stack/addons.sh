# shellcheck shell=bash
# lib/stack/addons.sh — repository OCA e gestione dei moduli Odoo (comando `addon`).
#
# Odoo legge solo la cartella active, che contiene link simbolici relativi ai
# moduli in repos_git (<repo>/<modulo>) e in repos_apps (<modulo>).

#######################################
# Clona i repository OCA_REPOS in repos_git sul branch ODOO_VERSION, o li
# aggiorna se sono già presenti. Un aggiornamento fallito non è un errore:
# resta la versione già scaricata.
# Globali:
#   OCA_REPOS, ODOO_REPOS_GIT, ODOO_VERSION
#######################################
setup_oca_repos() {
    step "Repository OCA (clone in $ODOO_REPOS_GIT, branch $ODOO_VERSION)"
    local repo name dst
    for repo in "${OCA_REPOS[@]}"; do
        name="${repo#*/}"
        dst="$ODOO_REPOS_GIT/$name"
        if [ -d "$dst/.git" ]; then
            as_odoo git -C "$dst" pull --ff-only -q || warn "pull fallito per $repo, lascio la versione presente"
        else
            as_odoo git clone -q --depth 1 --branch "$ODOO_VERSION" "https://github.com/$repo.git" "$dst"
        fi
        ok "$repo → repos_git/$name"
    done
}

#######################################
# Esegue un comando come utente odoo, con HOME nella sua home.
# Argomenti:
#   $@ - comando e argomenti
#######################################
as_odoo() { runuser -u "$ODOO_USER" -- env HOME="$ODOO_HOME" "$@"; }

#######################################
# Crea modules.txt con le sole istruzioni, di proprietà dell'utente odoo.
# Globali:
#   ODOO_LIST, ODOO_USER, TEMPLATES_DIR
#######################################
write_module_list_template() {
    render_template "$TEMPLATES_DIR/odoo/modules.txt" "$ODOO_LIST"
    chown "$ODOO_USER:$ODOO_USER" "$ODOO_LIST"
}

#######################################
# Lancia il resolver Python: risolve modules.txt e le dipendenze, crea i link
# in active, aggiorna da_revisionare.txt e dipendenze_mancanti.txt e scrive
# requirements.txt per l'immagine Odoo.
# Globali:
#   RESOLVER e le variabili ODOO_* dei percorsi
#######################################
run_resolver() {
    python3 "$RESOLVER" \
        --owner "$ODOO_USER" \
        --list "$ODOO_LIST" \
        --git-root "$ODOO_REPOS_GIT" \
        --apps-root "$ODOO_REPOS_APPS" \
        --active "$ODOO_ACTIVE" \
        --core "$ODOO_CORE_LIST" \
        --review "$ODOO_REVIEW" \
        --missing "$ODOO_MISSING" \
        --req-out "$ODOO_STACK_DIR/requirements.txt"
}

#######################################
# `addon sync`: risolve i moduli, ricostruisce l'immagine Odoo con le
# librerie Python richieste e riavvia Odoo.
# Se modules.txt non esiste lo crea vuoto e si ferma, senza errore.
# Globali:
#   ODOO_LIST, ODOO_REPOS_GIT, ODOO_REPOS_APPS, ODOO_ACTIVE
#######################################
sync_addons() {
    step "Sincronizzazione moduli (lista: $ODOO_LIST)"
    if [ ! -f "$ODOO_LIST" ]; then
        write_module_list_template
        warn "lista creata in $ODOO_LIST: inserisci i moduli e rilancia 'addon sync'"
        return 0
    fi
    ensure_core_list
    run_resolver
    chmod -R a+rX "$ODOO_REPOS_GIT" "$ODOO_REPOS_APPS" "$ODOO_ACTIVE"
    sync_server_wide_modules
    odoo_compose build
    odoo_compose up -d
    restart_odoo
    ok "moduli sincronizzati, Odoo riavviato"
    echo "In Odoo: Impostazioni → Modalità sviluppatore → Aggiorna elenco app."
}

#######################################
# Elenca i moduli trovati sotto una cartella, cercando __manifest__.py a una
# profondità fissa. Stampa i percorsi relativi alla cartella, ordinati e indentati.
# Argomenti:
#   $1 - cartella radice
#   $2 - profondità del manifest (3 per <repo>/<modulo>/, 2 per <modulo>/)
#######################################
list_manifests() {
    local root="$1" depth="$2"
    find "$root" -mindepth "$depth" -maxdepth "$depth" -name '__manifest__.py' 2>/dev/null \
        | sed -e "s#^$root/##" -e 's#/__manifest__.py$##' | sort | sed 's/^/  /'
}

#######################################
# `addon list`: elenca i moduli in repos_git, in repos_apps e quelli attivi.
#######################################
addon_list() {
    echo "Moduli in repos_git:"
    list_manifests "$ODOO_REPOS_GIT" 3
    echo "Moduli in repos_apps:"
    list_manifests "$ODOO_REPOS_APPS" 2
    echo "Moduli attivi (in active):"
    find "$ODOO_ACTIVE" -mindepth 1 -maxdepth 1 -printf '  %f -> %l\n' | sort
}

#######################################
# `addon link`: collega a active un modulo di repos_git, senza passare da
# modules.txt, e riavvia Odoo.
# Argomenti:
#   $1 - modulo nella forma <repo>/<modulo>, per esempio web/web_responsive
# Esce:
#   con codice 1 se l'argomento non è valido o il modulo non esiste
#######################################
addon_link() {
    local arg="${1:-}"
    [[ "$arg" == */* && "$arg" != *..* ]] || die "uso: addon link <repo>/<modulo>  (es. web/web_responsive)"
    [ -f "$ODOO_REPOS_GIT/$arg/__manifest__.py" ] || die "modulo non trovato in repos_git: $arg"
    local name="${arg##*/}"
    as_odoo ln -sfn "../repos_git/$arg" "$ODOO_ACTIVE/$name"
    sync_server_wide_modules
    restart_odoo
    ok "collegato $name (riavviato $ODOO_CONTAINER)"
}

#######################################
# `addon unlink`: rimuove il link di un modulo da active e riavvia Odoo.
# Il modulo resta nel suo repository e in modules.txt.
# Argomenti:
#   $1 - nome del modulo
# Esce:
#   con codice 1 se il modulo non è attivo
#######################################
addon_unlink() {
    local arg="${1:-}"
    [ -n "$arg" ] || die "uso: addon unlink <modulo>"
    [ -L "$ODOO_ACTIVE/$arg" ] || die "$arg non risulta attivo"
    rm -f "$ODOO_ACTIVE/$arg"
    sync_server_wide_modules
    restart_odoo
    ok "scollegato $arg (riavviato $ODOO_CONTAINER)"
}

#######################################
# Smista i sottocomandi di `addon`.
# Argomenti:
#   $1 - sottocomando: sync | list | link | unlink (default list)
#   $2 - argomento del sottocomando, se previsto
#######################################
addon_cmd() {
    local act="${1:-list}"
    case "$act" in
        sync)   sync_addons ;;
        list)   addon_list ;;
        link)   addon_link "${2:-}" ;;
        unlink) addon_unlink "${2:-}" ;;
        *) die "addon: comando sconosciuto '$act' (sync | list | link | unlink)" ;;
    esac
}
