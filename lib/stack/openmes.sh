# shellcheck shell=bash
# lib/stack/openmes.sh — OpenMES, compilato dal repository OPENMES_REPO.
#
# Usa un compose dedicato (docker-compose.stack.yml) che sostituisce il
# PostgreSQL del repository con stack-postgres e attiva il profilo
# "connectivity" (listener MQTT e broker Mosquitto di test).

#######################################
# Esegue docker compose sul progetto OpenMES con il compose dello stack.
# Argomenti:
#   $@ - sottocomando e opzioni di docker compose
#######################################
openmes_compose() {
    docker compose --project-directory "$OPENMES_DIR" -f "$OPENMES_DIR/docker-compose.stack.yml" "$@"
}

#######################################
# Clona il repository OpenMES in OPENMES_DIR, o lo aggiorna se è già presente.
# Globali:
#   OPENMES_DIR, OPENMES_REPO
#######################################
fetch_openmes_source() {
    if [ -d "$OPENMES_DIR/.git" ]; then
        git -C "$OPENMES_DIR" pull --ff-only --quiet
    else
        git clone --depth 1 --quiet "$OPENMES_REPO" "$OPENMES_DIR"
    fi
}

#######################################
# Restituisce la APP_KEY di Laravel: quella già presente in .env, oppure una
# nuova chiave casuale. Una chiave esistente va conservata, perché cambiarla
# invalida sessioni e dati cifrati.
# Globali:
#   OPENMES_DIR
# Output:
#   la chiave su stdout, nel formato base64:<...>
#######################################
openmes_app_key() {
    local key=""
    if [ -f "$OPENMES_DIR/.env" ]; then
        key="$(grep -E '^APP_KEY=' "$OPENMES_DIR/.env" | cut -d= -f2- || true)"
    fi
    [ -n "$key" ] || key="base64:$(head -c32 /dev/urandom | base64 | tr -d '\n')"
    printf '%s\n' "$key"
}

#######################################
# Genera .env, la configurazione di Mosquitto e il compose dello stack nella
# cartella di OpenMES. Il .env ha permessi 600 perché contiene la APP_KEY.
# Globali:
#   OPENMES_DIR, OPENMES_HTTP_PORT, OPENMES_HTTPS_PORT, TEMPLATES_DIR
#######################################
write_openmes_config() {
    local tpl="$TEMPLATES_DIR/openmes"
    local OPENMES_APP_KEY
    OPENMES_APP_KEY="$(openmes_app_key)"
    mkdir -p "$OPENMES_DIR/deploy/mosquitto"
    render_template "$tpl/env" "$OPENMES_DIR/.env" \
        OPENMES_HTTP_PORT OPENMES_HTTPS_PORT OPENMES_APP_KEY
    chmod 600 "$OPENMES_DIR/.env"
    render_template "$tpl/mosquitto.conf" "$OPENMES_DIR/deploy/mosquitto/mosquitto.conf"
    # Le variabili ${...} di questo file le risolve docker compose leggendo .env.
    render_template "$tpl/docker-compose.stack.yml" "$OPENMES_DIR/docker-compose.stack.yml"
}

#######################################
# Installa o aggiorna OpenMES: sorgente, configurazione, build dell'immagine e
# avvio dei container con il profilo connectivity. Ripetibile.
# Globali:
#   OPENMES_HTTP_PORT
#######################################
setup_openmes() {
    step "OpenMES: sorgente da GitHub e configurazione"
    fetch_openmes_source
    write_openmes_config

    step "OpenMES: build (la prima volta richiede alcuni minuti)"
    openmes_compose build backend
    openmes_compose --profile connectivity up -d
    wait_for "OpenMES" http_ok "http://localhost:${OPENMES_HTTP_PORT}/login"
}
