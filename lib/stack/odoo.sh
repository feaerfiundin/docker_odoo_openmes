# shellcheck shell=bash
# lib/stack/odoo.sh — Odoo (container stack-odoo, immagine derivata stack-odoo:<versione>).
#
# L'immagine derivata aggiunge all'immagine ufficiale le librerie Python
# richieste dai moduli collegati (requirements.txt, generato da `addon sync`).
# Il container non pubblica porte: in prod si raggiunge tramite il Caddy dello
# stack, in test un overlay apre la porta ODOO_PORT.

#######################################
# Esegue docker compose sul progetto di Odoo (con l'overlay di test, se presente).
# Argomenti:
#   $@ - sottocomando e opzioni di docker compose
#######################################
odoo_compose() {
    local args
    mapfile -t args < <(compose_file_args "$ODOO_STACK_DIR/docker-compose.yml")
    docker compose "${args[@]}" "$@"
}

#######################################
# Riavvia il container Odoo, per fargli rileggere i moduli in active.
#######################################
restart_odoo() { docker restart "$ODOO_CONTAINER" >/dev/null; }

#######################################
# Verifica che Odoo risponda, interrogandolo dall'interno del container: così
# funziona anche quando nessuna porta è pubblicata.
# Ritorna:
#   0 se la pagina di login risponde, diverso da 0 altrimenti
#######################################
odoo_http_ok() {
    docker exec "$ODOO_CONTAINER" python3 -c \
        "import urllib.request; urllib.request.urlopen('http://localhost:8069/web/login', timeout=5)"
}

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
# Calcola l'hash pbkdf2-sha512 della master password di Odoo, nel formato che
# Odoo accetta per admin_passwd. Così la password in chiaro non finisce in
# odoo.conf. L'hash viene calcolato con la libreria passlib dell'immagine Odoo
# e la password passa su stdin, non sulla riga di comando.
# Globali:
#   ODOO_BASE_IMAGE, ODOO_MASTER_PASSWORD
# Output:
#   l'hash su stdout
#######################################
odoo_master_hash() {
    printf '%s' "$ODOO_MASTER_PASSWORD" | docker run --rm -i --entrypoint python3 "$ODOO_BASE_IMAGE" -c \
        'import sys
from passlib.context import CryptContext
print(CryptContext(schemes=["pbkdf2_sha512"]).hash(sys.stdin.read()))'
}

#######################################
# Crea, se manca, il gruppo di sistema ODOO_CONF_GROUP e ne restituisce il GID.
# Il gruppo serve solo a far leggere odoo.conf al container (group_add):
# se qualcuno ne è membro sull'host, potrebbe leggere le password.
# Globali:
#   ODOO_CONF_GROUP
# Output:
#   il GID su stdout
# Esce:
#   con codice 1 se il gruppo non si può creare
#######################################
ensure_odoo_conf_group() {
    if ! getent group "$ODOO_CONF_GROUP" >/dev/null; then
        groupadd --system "$ODOO_CONF_GROUP" || die "impossibile creare il gruppo $ODOO_CONF_GROUP"
    fi
    local members
    members="$(getent group "$ODOO_CONF_GROUP" | cut -d: -f4)"
    [ -z "$members" ] || warn "il gruppo $ODOO_CONF_GROUP ha membri ($members): possono leggere odoo.conf"
    getent group "$ODOO_CONF_GROUP" | cut -d: -f3
}

#######################################
# Moduli da caricare all'avvio di Odoo: base e web, più queue_job quando è
# collegato in active (il suo job runner parte solo se è server-wide; se non è
# disponibile, Odoo registrerebbe un errore a ogni avvio).
# Globali:
#   ODOO_ACTIVE
# Output:
#   l'elenco separato da virgole
#######################################
odoo_server_wide_modules() {
    if [ -f "$ODOO_ACTIVE/queue_job/__manifest__.py" ]; then
        echo "base,web,queue_job"
    else
        echo "base,web"
    fi
}

#######################################
# Aggiorna server_wide_modules in odoo.conf dopo che i moduli in active sono
# cambiati. Riscrive il file sul posto (stesso inode, permessi e proprietario
# invariati), così il container lo vede al riavvio.
# Globali:
#   ODOO_STACK_DIR
#######################################
sync_server_wide_modules() {
    local conf="$ODOO_STACK_DIR/odoo.conf" want content
    [ -f "$conf" ] || return 0
    if ! grep -q '^server_wide_modules = ' "$conf"; then
        warn "odoo.conf senza server_wide_modules: rilancia l'installazione dello stack per aggiornarlo"
        return 0
    fi
    want="server_wide_modules = $(odoo_server_wide_modules)"
    grep -qxF "$want" "$conf" && return 0
    content="$(sed "s/^server_wide_modules = .*/$want/" "$conf")"
    printf '%s\n' "$content" > "$conf"
    ok "odoo.conf: $want"
}

#######################################
# Genera odoo.conf, Dockerfile, docker-compose.yml e l'overlay di test.
# odoo.conf contiene la password del database e l'hash della master password:
# appartiene a root, gruppo ODOO_CONF_GROUP, permessi 640. Il container Odoo
# riceve quel gruppo come gruppo supplementare, quindi è l'unico a leggerlo.
# requirements.txt viene creato vuoto solo se non esiste, perché lo aggiorna
# `addon sync`.
# Globali:
#   ODOO_STACK_DIR, TEMPLATES_DIR e le variabili usate nei template
#######################################
write_odoo_config() {
    local dir="$ODOO_STACK_DIR" tpl="$TEMPLATES_DIR/odoo"
    local ODOO_MASTER_HASH ODOO_PROXY_MODE ODOO_CONF_GID ODOO_SERVER_WIDE_MODULES
    mkdir -p "$dir"
    [ -f "$dir/requirements.txt" ] || : > "$dir/requirements.txt"

    ODOO_MASTER_HASH="$(odoo_master_hash)" || die "impossibile calcolare l'hash della master password"
    [[ "$ODOO_MASTER_HASH" == '$pbkdf2-sha512$'* ]] || die "hash della master password non valido"
    if is_prod; then ODOO_PROXY_MODE=True; else ODOO_PROXY_MODE=False; fi
    ODOO_CONF_GID="$(ensure_odoo_conf_group)" || exit 1
    ODOO_SERVER_WIDE_MODULES="$(odoo_server_wide_modules)"
    resolve_odoo_tuning
    tune_warnings
    (umask 077; render_template "$tpl/odoo.conf" "$dir/odoo.conf" \
        PG_ODOO_PASSWORD ODOO_MASTER_HASH ODOO_PROXY_MODE ODOO_WORKERS ODOO_MAX_CRON_THREADS \
        ODOO_GEVENT_PORT ODOO_LIMIT_TIME_CPU ODOO_LIMIT_TIME_REAL ODOO_LIMIT_REQUEST \
        ODOO_LIMIT_MEMORY_SOFT ODOO_LIMIT_MEMORY_HARD ODOO_DB_MAXCONN ODOO_DB_MAXCONN_GEVENT \
        ODOO_SERVER_WIDE_MODULES \
        ODOO_QUEUE_JOB_CHANNELS)
    chown "root:$ODOO_CONF_GID" "$dir/odoo.conf"
    chmod 640 "$dir/odoo.conf"

    render_template "$tpl/Dockerfile" "$dir/Dockerfile" ODOO_BASE_IMAGE
    # Le cartelle dei moduli sono montate con il loro nome: così i link relativi
    # ../repos_git/... in active funzionano anche dentro il container.
    render_template "$tpl/docker-compose.yml" "$dir/docker-compose.yml" \
        ODOO_IMAGE ODOO_PORT ODOO_ACTIVE ODOO_REPOS_GIT ODOO_REPOS_APPS ODOO_CONF_GID
    write_test_overlay "$tpl/docker-compose.test.yml" "$dir/docker-compose.yml" ODOO_PORT
}

#######################################
# Installa o aggiorna Odoo: configurazione, build dell'immagine, schema del
# database alla prima esecuzione, credenziali admin, avvio del container.
# Ripetibile.
# Globali:
#   ODOO_VERSION, ODOO_CONTAINER, ODOO_ADMIN_LOGIN, ODOO_ADMIN_PASSWORD
#######################################
setup_odoo() {
    step "Odoo $ODOO_VERSION (container $ODOO_CONTAINER$(is_prod && echo ', dietro Caddy' || echo ", porta $ODOO_PORT"))"
    write_odoo_config
    ok "processi: workers $ODOO_WORKERS, db_maxconn $ODOO_DB_MAXCONN/$ODOO_DB_MAXCONN_GEVENT (gevent), PostgreSQL max_connections $PG_MAX_CONNECTIONS, queue_job $ODOO_QUEUE_JOB_CHANNELS (dettagli: tune_odoo.sh)"
    ensure_core_list
    odoo_compose build
    if ! odoo_initialized; then
        step "Creazione schema Odoo (modulo base)"
        odoo_compose run --rm --no-deps odoo odoo -d odoo -i base --without-demo=all --stop-after-init
    fi
    set_odoo_admin_credentials "$ODOO_ADMIN_LOGIN" "$ODOO_ADMIN_PASSWORD"
    odoo_compose up -d --remove-orphans
    wait_for "Odoo" odoo_http_ok
}

#######################################
# Imposta login e password dell'utente admin di Odoo tramite odoo shell.
# Lo script passa su stdin, quindi la password non compare nella lista dei
# processi. Ripetibile: riporta sempre l'admin ai valori configurati.
# Argomenti:
#   $1 - login (validato da load_secrets)
#   $2 - password (validata da load_secrets)
#######################################
set_odoo_admin_credentials() {
    local login="$1" password="$2"
    echo "u = env.ref('base.user_admin'); u.write({'login': '$login', 'password': '$password'}); env.cr.commit()" \
        | odoo_compose run --rm -T --no-deps odoo odoo shell -d odoo --no-http >/dev/null
}
