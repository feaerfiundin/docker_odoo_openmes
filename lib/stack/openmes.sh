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
# Normalizza l'URL di un repository per confrontarlo con un altro: minuscole
# (GitHub non distingue maiuscole nei nomi), senza "/" e ".git" finali.
# Argomenti:
#   $1 - URL del repository
# Output:
#   l'URL normalizzato su stdout
#######################################
normalize_repo_url() {
    local url="${1,,}"
    url="${url%/}"
    printf '%s\n' "${url%.git}"
}

#######################################
# Clona il repository OpenMES in OPENMES_DIR, o lo aggiorna se è già presente.
# Se la copia esistente proviene da un repository diverso da OPENMES_REPO
# (per esempio si è passati dall'originale a un fork), la sostituisce.
# Globali:
#   OPENMES_DIR, OPENMES_REPO
#######################################
fetch_openmes_source() {
    if [ ! -d "$OPENMES_DIR/.git" ]; then
        git clone --depth 1 --quiet "$OPENMES_REPO" "$OPENMES_DIR"
        return
    fi
    local origin
    origin="$(git -C "$OPENMES_DIR" config --get remote.origin.url || true)"
    if [ "$(normalize_repo_url "$origin")" = "$(normalize_repo_url "$OPENMES_REPO")" ]; then
        git -C "$OPENMES_DIR" pull --ff-only --quiet
    else
        warn "OpenMES: origine cambiata ($origin → $OPENMES_REPO), rifaccio il clone"
        replace_openmes_source
    fi
}

#######################################
# Sostituisce la copia di OpenMES con un nuovo clone di OPENMES_REPO.
# Il clone avviene in una cartella temporanea: se fallisce, la copia
# esistente resta intatta. Il file .env passa alla nuova copia, così la
# APP_KEY (e quindi sessioni e dati cifrati) resta la stessa. Gli altri file
# generati vengono riscritti subito dopo da write_openmes_config; i dati dei
# container sono in volumi Docker e non vengono toccati.
# Globali:
#   OPENMES_DIR, OPENMES_REPO
# Esce:
#   con codice 1 se il clone fallisce
#######################################
replace_openmes_source() {
    local tmp="$OPENMES_DIR.new"
    rm -rf "$tmp"
    git clone --depth 1 --quiet "$OPENMES_REPO" "$tmp" \
        || { rm -rf "$tmp"; die "clone di $OPENMES_REPO fallito: resta la copia esistente in $OPENMES_DIR"; }
    if [ -f "$OPENMES_DIR/.env" ]; then
        cp -a "$OPENMES_DIR/.env" "$tmp/.env"
    fi
    rm -rf "$OPENMES_DIR"
    mv "$tmp" "$OPENMES_DIR"
    ok "OpenMES: sorgente sostituita con $OPENMES_REPO (.env conservato)"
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
