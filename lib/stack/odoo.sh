# shellcheck shell=bash
# lib/stack/odoo.sh — Odoo (container stack-odoo, immagine derivata stack-odoo:<versione>).
#
# L'immagine derivata aggiunge all'immagine ufficiale le librerie Python
# richieste dai moduli collegati (requirements.txt, generato da `addon sync`).

#######################################
# Esegue docker compose sul progetto di Odoo.
# Argomenti:
#   $@ - sottocomando e opzioni di docker compose
#######################################
odoo_compose() { docker compose -f "$ODOO_STACK_DIR/docker-compose.yml" "$@"; }

#######################################
# Riavvia il container Odoo, per fargli rileggere i moduli in active.
#######################################
restart_odoo() { docker restart "$ODOO_CONTAINER" >/dev/null; }

#######################################
# Verifica se il database odoo è già inizializzato (modulo base installato).
# Ritorna:
#   0 se il modulo base risulta installato, 1 altrimenti
#######################################
odoo_initialized() {
    pg_query "SELECT state FROM ir_module_module WHERE name='base'" -d odoo 2>/dev/null | grep -q installed
}

#######################################
# Scrive l'elenco dei moduli nativi dell'immagine Odoo di base.
# Il resolver lo usa per non cercare i moduli core nei repository.
# Globali:
#   ODOO_BASE_IMAGE, ODOO_CORE_LIST
# Esce:
#   con codice 1 se l'elenco non si può leggere o risulta vuoto
#######################################
write_core_list() {
    local out="$ODOO_CORE_LIST"
    local py='import os, odoo.addons as a
for d in sorted(os.listdir(a.__path__[0])):
    if os.path.isfile(os.path.join(a.__path__[0], d, "__manifest__.py")):
        print(d)'
    docker run --rm --entrypoint python3 "$ODOO_BASE_IMAGE" -c "$py" > "$out.tmp" \
        || die "impossibile leggere i moduli nativi da $ODOO_BASE_IMAGE"
    [ -s "$out.tmp" ] || die "lista moduli nativi vuota"
    mv "$out.tmp" "$out"
    ok "moduli nativi Odoo: $(wc -l < "$out") (da $ODOO_BASE_IMAGE)"
}

#######################################
# Scrive l'elenco dei moduli nativi solo se manca o è vuoto.
#######################################
ensure_core_list() { [ -s "$ODOO_CORE_LIST" ] || write_core_list; }

#######################################
# Genera odoo.conf, Dockerfile e docker-compose.yml dai template.
# requirements.txt viene creato vuoto solo se non esiste, perché lo
# aggiorna `addon sync`.
# Globali:
#   ODOO_STACK_DIR, TEMPLATES_DIR e le variabili usate nei template
#######################################
write_odoo_config() {
    local dir="$ODOO_STACK_DIR" tpl="$TEMPLATES_DIR/odoo"
    mkdir -p "$dir"
    [ -f "$dir/requirements.txt" ] || : > "$dir/requirements.txt"
    render_template "$tpl/odoo.conf" "$dir/odoo.conf"
    render_template "$tpl/Dockerfile" "$dir/Dockerfile" ODOO_BASE_IMAGE
    # Le cartelle dei moduli sono montate con il loro nome: così i link relativi
    # ../repos_git/... in active funzionano anche dentro il container.
    render_template "$tpl/docker-compose.yml" "$dir/docker-compose.yml" \
        ODOO_IMAGE ODOO_PORT ODOO_ACTIVE ODOO_REPOS_GIT ODOO_REPOS_APPS
}

#######################################
# Installa o aggiorna Odoo: configurazione, build dell'immagine, schema del
# database alla prima esecuzione, credenziali admin, avvio del container.
# Ripetibile.
# Globali:
#   ODOO_VERSION, ODOO_PORT, ODOO_CONTAINER
#######################################
setup_odoo() {
    step "Odoo $ODOO_VERSION (container $ODOO_CONTAINER, porta $ODOO_PORT)"
    write_odoo_config
    ensure_core_list
    odoo_compose build
    if ! odoo_initialized; then
        step "Creazione schema Odoo (modulo base)"
        odoo_compose run --rm --no-deps odoo odoo -d odoo -i base --without-demo=all --stop-after-init
    fi
    set_odoo_admin_credentials odoo odoo
    odoo_compose up -d
    wait_for "Odoo" http_ok "http://localhost:${ODOO_PORT}/web/login"
}

#######################################
# Imposta login e password dell'utente admin di Odoo tramite odoo shell.
# Ripetibile.
# Argomenti:
#   $1 - login
#   $2 - password
#######################################
set_odoo_admin_credentials() {
    local login="$1" password="$2"
    echo "u = env.ref('base.user_admin'); u.write({'login': '$login', 'password': '$password'}); env.cr.commit()" \
        | odoo_compose run --rm -T --no-deps odoo odoo shell -d odoo --no-http >/dev/null
}
