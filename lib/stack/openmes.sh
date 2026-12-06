# shellcheck shell=bash
# lib/stack/openmes.sh — OpenMES, compilato dal branch OPENMES_BRANCH del repository OPENMES_REPO.
#
# Usa un compose dedicato (docker-compose.stack.yml) che sostituisce il
# PostgreSQL del repository con stack-postgres e attiva il profilo
# "connectivity" (listener MQTT e broker Mosquitto di test).

#######################################
# Esegue docker compose sul progetto OpenMES con il compose dello stack (e
# l'overlay di test, se presente).
# Argomenti:
#   $@ - sottocomando e opzioni di docker compose
#######################################
openmes_compose() {
    local args
    mapfile -t args < <(compose_file_args "$OPENMES_DIR/docker-compose.stack.yml")
    docker compose --project-directory "$OPENMES_DIR" "${args[@]}" "$@"
}

#######################################
# Verifica che il backend di OpenMES risponda, interrogandolo dall'interno del
# container: così funziona anche quando nessuna porta è pubblicata.
# Ritorna:
#   0 se la pagina di login risponde, diverso da 0 altrimenti
#######################################
openmes_http_ok() {
    docker exec "$OPENMES_BACKEND_CONTAINER" php -r \
        'exit(@file_get_contents("http://localhost:8000/login") === false ? 1 : 0);'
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
# Legge il valore di una chiave dal .env esistente di OpenMES.
# Argomenti:
#   $1 - nome della chiave
# Output:
#   il valore su stdout, vuoto se il file o la chiave non esistono
#######################################
openmes_env_value() {
    [ -f "$OPENMES_DIR/.env" ] || return 0
    sed -n "s/^$1=//p" "$OPENMES_DIR/.env" | tail -n1
}

#######################################
# Restituisce la APP_KEY di Laravel: quella già presente in .env, oppure una
# nuova chiave casuale. Una chiave esistente va conservata, perché cambiarla
# invalida sessioni e dati cifrati.
# Output:
#   la chiave su stdout, nel formato base64:<...>
#######################################
openmes_app_key() {
    local key
    key="$(openmes_env_value APP_KEY)"
    [ -n "$key" ] || key="base64:$(head -c32 /dev/urandom | base64 | tr -d '\n')"
    printf '%s\n' "$key"
}

#######################################
# Restituisce il segreto di Reverb: quello già presente in .env, oppure uno
# nuovo casuale. Sostituisce il valore fisso "openmessecret" del repository.
# Output:
#   il segreto su stdout
#######################################
openmes_reverb_secret() {
    local secret
    secret="$(openmes_env_value REVERB_APP_SECRET)"
    [ -n "$secret" ] || secret="$(generate_secret)"
    printf '%s\n' "$secret"
}

#######################################
# Genera .env, la configurazione di Mosquitto, il compose dello stack e il suo
# overlay di test nella cartella di OpenMES. Il .env ha permessi 600 perché
# contiene APP_KEY, password del database, dell'admin e segreto di Reverb.
# In prod l'URL è https://OPENMES_DOMAIN e i cookie di sessione sono "secure".
# Globali:
#   OPENMES_DIR, OPENMES_DOMAIN, OPENMES_HTTP_PORT, OPENMES_HTTPS_PORT,
#   TEMPLATES_DIR e le password caricate da load_secrets
#######################################
write_openmes_config() {
    local tpl="$TEMPLATES_DIR/openmes"
    local OPENMES_APP_KEY OPENMES_REVERB_SECRET OPENMES_APP_URL OPENMES_STATEFUL_DOMAINS OPENMES_SECURE_COOKIE
    OPENMES_APP_KEY="$(openmes_app_key)"
    OPENMES_REVERB_SECRET="$(openmes_reverb_secret)"
    if is_prod; then
        OPENMES_APP_URL="https://$OPENMES_DOMAIN"
        OPENMES_STATEFUL_DOMAINS="$OPENMES_DOMAIN"
        OPENMES_SECURE_COOKIE=true
    else
        OPENMES_APP_URL="http://localhost:${OPENMES_HTTP_PORT}"
        OPENMES_STATEFUL_DOMAINS="localhost,localhost:${OPENMES_HTTP_PORT},localhost:${OPENMES_HTTPS_PORT}"
        OPENMES_SECURE_COOKIE=false
    fi
    (umask 077; render_template "$tpl/env" "$OPENMES_DIR/.env" \
        OPENMES_HTTP_PORT OPENMES_HTTPS_PORT OPENMES_APP_KEY OPENMES_APP_URL \
        OPENMES_STATEFUL_DOMAINS OPENMES_SECURE_COOKIE PG_OPENMES_PASSWORD \
        OPENMES_ADMIN_USER OPENMES_ADMIN_EMAIL OPENMES_ADMIN_PASSWORD OPENMES_REVERB_SECRET)
    chmod 600 "$OPENMES_DIR/.env"

    write_mosquitto_config
    # Le variabili ${...} di questi file le risolve docker compose leggendo .env.
    render_template "$tpl/docker-compose.stack.yml" "$OPENMES_DIR/docker-compose.stack.yml"
    write_test_overlay "$tpl/docker-compose.stack.test.yml" "$OPENMES_DIR/docker-compose.stack.yml"
}

#######################################
# Genera la configurazione di Mosquitto in OPENMES_STACK_CONF_DIR.
# test: accesso anonimo, WebSocket 9001.
# prod: accesso solo con utente e password; il file passwd contiene gli
#       utenti di OpenMES e delle macchine con password in hash, appartiene
#       all'utente mosquitto del container e ha permessi 600.
# Globali:
#   OPENMES_STACK_CONF_DIR, MOSQUITTO_UID, MQTT_* (utenti e password)
#######################################
write_mosquitto_config() {
    local dir="$OPENMES_STACK_CONF_DIR/mosquitto" tpl="$TEMPLATES_DIR/openmes"
    install -d -m 755 "$dir"
    if ! is_prod; then
        render_template "$tpl/mosquitto.test.conf" "$dir/mosquitto.conf"
        rm -f "$dir/passwd"
        return 0
    fi
    render_template "$tpl/mosquitto.prod.conf" "$dir/mosquitto.conf"
    chmod 644 "$dir/mosquitto.conf"
    # Le password in chiaro vengono scritte in un file temporaneo (600) e
    # convertite in hash da mosquitto_passwd -U: nessuna password sulla riga
    # di comando.
    (umask 077; printf '%s:%s\n%s:%s\n' \
        "$MQTT_OPENMES_USER" "$MQTT_OPENMES_PASSWORD" \
        "$MQTT_DEVICE_USER" "$MQTT_DEVICE_PASSWORD" > "$dir/passwd")
    docker run --rm -v "$dir:/m" --entrypoint mosquitto_passwd eclipse-mosquitto:2 -U /m/passwd \
        || { rm -f "$dir/passwd"; die "impossibile generare il file passwd di Mosquitto"; }
    grep -q ':\$7\$' "$dir/passwd" || { rm -f "$dir/passwd"; die "file passwd di Mosquitto senza hash"; }
    chown "$MOSQUITTO_UID:$MOSQUITTO_UID" "$dir/passwd"
    chmod 600 "$dir/passwd"
}

#######################################
# Installa o aggiorna OpenMES: sorgente, configurazione, build dell'immagine e
# avvio dei container con il profilo connectivity. Ripetibile.
# In prod Mosquitto viene avvisato con SIGHUP di rileggere il file passwd.
#######################################
setup_openmes() {
    step "OpenMES: sorgente da GitHub e configurazione"
    fetch_openmes_source
    write_openmes_config

    step "OpenMES: build (la prima volta richiede alcuni minuti)"
    openmes_compose build backend
    openmes_compose --profile connectivity up -d --remove-orphans
    if is_prod; then
        docker kill -s HUP "$MOSQUITTO_CONTAINER" >/dev/null 2>&1 || true
    fi
    wait_for "OpenMES" openmes_http_ok
}
