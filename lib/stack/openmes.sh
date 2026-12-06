# shellcheck shell=bash
# lib/stack/openmes.sh — OpenMES, compilato dal branch OPENMES_BRANCH del repository OPENMES_REPO.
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
# Clona il branch OPENMES_BRANCH di OPENMES_REPO in OPENMES_DIR, o lo aggiorna
# se la copia è già presente. Se la copia esistente proviene da un altro
# repository o è su un altro branch, la sostituisce con un nuovo clone.
# Globali:
#   OPENMES_DIR, OPENMES_REPO, OPENMES_BRANCH
#######################################
fetch_openmes_source() {
    if [ ! -d "$OPENMES_DIR/.git" ]; then
        clone_openmes "$OPENMES_DIR" \
            || die "clone di $OPENMES_REPO (branch $OPENMES_BRANCH) fallito"
        return
    fi
    local origin branch
    origin="$(git -C "$OPENMES_DIR" config --get remote.origin.url || true)"
    branch="$(git -C "$OPENMES_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    if [ "$(normalize_repo_url "$origin")" != "$(normalize_repo_url "$OPENMES_REPO")" ]; then
        warn "OpenMES: origine cambiata ($origin → $OPENMES_REPO), rifaccio il clone"
        replace_openmes_source
    elif [ "$branch" != "$OPENMES_BRANCH" ]; then
        warn "OpenMES: branch cambiato ($branch → $OPENMES_BRANCH), rifaccio il clone"
        replace_openmes_source
    else
        update_openmes_source
    fi
}

#######################################
# Clona OPENMES_REPO a profondità 1, solo il branch OPENMES_BRANCH.
# Globali:
#   OPENMES_REPO, OPENMES_BRANCH
# Argomenti:
#   $1 - cartella di destinazione
# Ritorna:
#   0 se il clone riesce, diverso da 0 altrimenti
#######################################
clone_openmes() {
    git clone --depth 1 --single-branch --branch "$OPENMES_BRANCH" --quiet -- "$OPENMES_REPO" "$1"
}

#######################################
# Porta la copia esistente all'ultimo commit di OPENMES_BRANCH sul remoto.
# Usa fetch e reset invece di pull, così funziona anche se il branch è stato
# riscritto (rebase, force push). Le modifiche ai file tracciati in
# OPENMES_DIR vanno perse; i file non tracciati, come .env, restano.
# Globali:
#   OPENMES_DIR, OPENMES_BRANCH
# Esce:
#   con codice 1 se il fetch fallisce
#######################################
update_openmes_source() {
    local before after
    before="$(git -C "$OPENMES_DIR" rev-parse --short HEAD)"
    git -C "$OPENMES_DIR" fetch --depth 1 --quiet origin "$OPENMES_BRANCH" \
        || die "OpenMES: fetch del branch $OPENMES_BRANCH fallito"
    git -C "$OPENMES_DIR" reset --hard --quiet FETCH_HEAD
    after="$(git -C "$OPENMES_DIR" rev-parse --short HEAD)"
    if [ "$before" = "$after" ]; then
        ok "OpenMES: già aggiornato ($OPENMES_BRANCH @ $after)"
    else
        ok "OpenMES: aggiornato ($OPENMES_BRANCH $before → $after)"
    fi
}

#######################################
# Sostituisce la copia di OpenMES con un nuovo clone del branch richiesto.
# Il clone avviene in una cartella temporanea: se fallisce, la copia
# esistente resta intatta. Il file .env passa alla nuova copia, così la
# APP_KEY (e quindi sessioni e dati cifrati) resta la stessa. Gli altri file
# generati vengono riscritti subito dopo da write_openmes_config; i dati dei
# container sono in volumi Docker e non vengono toccati.
# Globali:
#   OPENMES_DIR, OPENMES_REPO, OPENMES_BRANCH
# Esce:
#   con codice 1 se il clone fallisce
#######################################
replace_openmes_source() {
    local tmp="$OPENMES_DIR.new"
    rm -rf "$tmp"
    clone_openmes "$tmp" || {
        rm -rf "$tmp"
        die "clone di $OPENMES_REPO (branch $OPENMES_BRANCH) fallito: resta la copia esistente in $OPENMES_DIR"
    }
    if [ -f "$OPENMES_DIR/.env" ]; then
        cp -a "$OPENMES_DIR/.env" "$tmp/.env"
    fi
    rm -rf "$OPENMES_DIR"
    mv "$tmp" "$OPENMES_DIR"
    ok "OpenMES: sorgente sostituita con $OPENMES_REPO, branch $OPENMES_BRANCH (.env conservato)"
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
