# shellcheck shell=bash
# lib/stack/security.sh — controlli di sicurezza: modalità, configurazione di
# produzione e verifica dell'installazione (comando `check`).

#######################################
# Impedisce di cambiare modalità su un'installazione esistente: un `install`
# in test su una VM di produzione riaprirebbe porte e rimetterebbe le
# password di test. La modalità viene registrata in MODE_FILE alla prima
# installazione; un'installazione precedente senza registro vale come test.
# Per forzare il cambio: STACK_FORCE_MODE=1.
# Globali:
#   MODE_FILE, STACK_MODE, STACK_DIR
# Esce:
#   con codice 1 se la modalità richiesta è diversa da quella installata
#######################################
check_mode_unchanged() {
    local installed=""
    if [ -f "$MODE_FILE" ]; then
        installed="$(cat "$MODE_FILE")"
    elif [ -d "$STACK_DIR/postgres" ]; then
        installed=test
    fi
    if [ -n "$installed" ] && [ "$installed" != "$STACK_MODE" ] && [ "${STACK_FORCE_MODE:-0}" != 1 ]; then
        die "lo stack è installato in modalità '$installed', richiesta '$STACK_MODE'. Controlla STACK_MODE in $STACK_CONF (per forzare: STACK_FORCE_MODE=1)"
    fi
}

#######################################
# Registra la modalità dell'installazione in MODE_FILE.
#######################################
record_mode() {
    mkdir -p "$(dirname "$MODE_FILE")"
    printf '%s\n' "$STACK_MODE" > "$MODE_FILE"
}

#######################################
# Valida la configurazione richiesta dalla produzione: domini e email per
# Let's Encrypt. In test non fa nulla.
# Globali:
#   ODOO_DOMAIN, OPENMES_DOMAIN, ACME_EMAIL
# Esce:
#   con codice 1 se un valore manca o non è valido
#######################################
validate_prod_config() {
    is_prod || return 0
    local name re_domain='^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$'
    for name in ODOO_DOMAIN OPENMES_DOMAIN; do
        [ -n "${!name}" ] || die "$name è obbligatorio in produzione (imposta in $STACK_CONF)"
        [[ "${!name}" =~ $re_domain ]] || die "$name: '${!name}' non è un nome di dominio valido (minuscole)"
    done
    [ "$ODOO_DOMAIN" != "$OPENMES_DOMAIN" ] || die "ODOO_DOMAIN e OPENMES_DOMAIN devono essere diversi"
    [[ "$ACME_EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] \
        || die "ACME_EMAIL è obbligatorio in produzione: indirizzo per gli avvisi di Let's Encrypt"
    [[ "$OPENMES_ADMIN_EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+$ ]] \
        || die "OPENMES_ADMIN_EMAIL non valido: '$OPENMES_ADMIN_EMAIL'"
}

#######################################
# Avvisa se il repository degli script è modificabile da utenti diversi da
# root. Gli script girano come root (e git_repos.sh anche da cron): chi può
# modificarli ottiene i privilegi di root. In produzione conviene tenere il
# repository in una cartella di root, per esempio /opt/stack-src.
# Globali:
#   STACK_ROOT
# Ritorna:
#   0 se il repository è sicuro, 1 se è stato emesso un avviso
#######################################
check_repo_ownership() {
    local bad
    bad="$(find "$STACK_ROOT" -maxdepth 3 \( ! -user root -o -perm /022 \) \
        \( -name '*.sh' -o -name '*.py' -o -type d \) -not -path '*/.git*' -print -quit 2>/dev/null)"
    if [ -n "$bad" ]; then
        warn "il repository $STACK_ROOT è modificabile da utenti non root (es. $bad): chi può modificarlo ottiene i privilegi di root"
        return 1
    fi
}

# ── Comando check ────────────────────────────────────────────────────────────

CHECK_ERRORS=0

#######################################
# Registra l'esito di un controllo di `check`.
# Argomenti:
#   $1 - ok | warn | err
#   $2 - descrizione
#######################################
check_result() {
    case "$1" in
        ok)   ok "$2" ;;
        warn) warn "$2" ;;
        err)  printf '\033[1;31m✗ %s\033[0m\n' "$2" >&2; CHECK_ERRORS=$((CHECK_ERRORS + 1)) ;;
    esac
}

#######################################
# Controlla che un file esista, appartenga a root e abbia permessi non più
# larghi di quelli indicati.
# Argomenti:
#   $1 - percorso
#   $2 - maschera dei permessi vietati per find -perm (es. 077 o 027)
#   $3 - descrizione
#######################################
check_file_private() {
    local file="$1" mask="$2" what="$3"
    if [ ! -e "$file" ]; then
        check_result warn "$what: $file non trovato"
    elif [ -n "$(find "$file" -perm "/$mask")" ]; then
        check_result err "$what: $file ha permessi troppo larghi ($(stat -c '%a' "$file"))"
    else
        check_result ok "$what: permessi $(stat -c '%a %U:%G' "$file")"
    fi
}

#######################################
# Elenca le porte pubblicate sull'host dai container dello stack.
# Output:
#   righe "container porta/protocollo"
#######################################
published_ports() {
    docker ps --filter "name=stack-" --filter "name=openmes-" --format '{{.Names}} {{.Ports}}' \
        | while read -r name ports; do
            printf '%s\n' "$ports" | tr ',' '\n' | grep -oE '[0-9]+->[0-9]+/(tcp|udp)' \
                | sed -E 's/^([0-9]+)->.*\/(.*)$/\1\/\2/' | sort -u | sed "s/^/$name /"
        done | sort -u
}

#######################################
# `check`: verifica la sicurezza dell'installazione in funzione e stampa un
# esito per ogni controllo. In test segnala come avvisi ciò che in prod
# sarebbe un errore.
# Controlli: modalità, file dei segreti, permessi e gruppo di odoo.conf, .env e passwd
# di Mosquitto, password di test in prod, porte pubblicate, accesso anonimo
# a MQTT, master password di Odoo in chiaro, proprietà del repository.
# Ritorna:
#   0 se non ci sono errori, 1 altrimenti
#######################################
security_check() {
    CHECK_ERRORS=0
    local sev_prod; if is_prod; then sev_prod=err; else sev_prod=warn; fi
    step "Verifica di sicurezza (modalità $STACK_MODE)"

    if [ -f "$MODE_FILE" ] && [ "$(cat "$MODE_FILE")" != "$STACK_MODE" ]; then
        check_result err "modalità installata '$(cat "$MODE_FILE")' diversa da quella configurata '$STACK_MODE'"
    fi

    if is_prod; then
        check_file_private "$SECRETS_FILE" 077 "segreti"
        local name value errors_before="$CHECK_ERRORS"
        for name in "${!SECRET_TEST_VALUES[@]}"; do
            value="$(read_secret_file_value "$name")"
            if [ -z "$value" ]; then
                check_result err "$name assente in $SECRETS_FILE"
            elif [ "$value" = "${SECRET_TEST_VALUES[$name]}" ] || [ "${#value}" -lt "$SECRET_MIN_LENGTH" ]; then
                check_result err "$name: password di test o troppo corta"
            fi
        done
        [ "$CHECK_ERRORS" -gt "$errors_before" ] || check_result ok "password di produzione: tutte presenti, non di test, almeno $SECRET_MIN_LENGTH caratteri"
    else
        check_result warn "modalità test: password note (odoo/odoo, openmes/openmes, postgres/postgres): non usare in produzione"
    fi

    check_file_private "$ODOO_STACK_DIR/odoo.conf" 027 "odoo.conf (password del database)"
    if [ -f "$ODOO_STACK_DIR/odoo.conf" ]; then
        local conf_group conf_members
        conf_group="$(stat -c '%G' "$ODOO_STACK_DIR/odoo.conf")"
        conf_members="$(getent group "$conf_group" | cut -d: -f4)"
        if [ "$conf_group" != "$ODOO_CONF_GROUP" ]; then
            check_result "$sev_prod" "odoo.conf appartiene al gruppo '$conf_group' invece di '$ODOO_CONF_GROUP'${conf_members:+ (membri: $conf_members)}"
        elif [ -n "$conf_members" ]; then
            check_result "$sev_prod" "il gruppo $ODOO_CONF_GROUP ha membri ($conf_members) che possono leggere odoo.conf"
        else
            check_result ok "odoo.conf leggibile solo da root e dal container Odoo (gruppo $ODOO_CONF_GROUP senza membri)"
        fi
    fi
    check_file_private "$POSTGRES_STACK_DIR/postgres.env" 077 "postgres.env (password del superuser)"
    check_file_private "$OPENMES_DIR/.env" 077 ".env di OpenMES"
    if [ -f "$ODOO_STACK_DIR/odoo.conf" ] && [ ! -r "$ODOO_STACK_DIR/odoo.conf" ]; then
        check_result warn "odoo.conf non leggibile da questo utente: master password e proxy_mode non verificati (esegui check con sudo)"
    elif [ -f "$ODOO_STACK_DIR/odoo.conf" ]; then
        if grep -qE '^admin_passwd = \$pbkdf2-sha512\$' "$ODOO_STACK_DIR/odoo.conf"; then
            check_result ok "master password di Odoo salvata come hash"
        else
            check_result "$sev_prod" "master password di Odoo in chiaro in odoo.conf"
        fi
        if is_prod && ! grep -q '^proxy_mode = True' "$ODOO_STACK_DIR/odoo.conf"; then
            check_result err "proxy_mode non attivo in odoo.conf"
        fi
        local workers
        workers="$(sed -n 's/^workers = //p' "$ODOO_STACK_DIR/odoo.conf")"
        if is_prod; then
            if [[ "${workers:-0}" =~ ^[1-9][0-9]*$ ]]; then
                check_result ok "Odoo in modalità multiprocesso ($workers worker)"
            else
                check_result err "Odoo senza worker (workers = ${workers:-assente}): in produzione serve la modalità multiprocesso"
            fi
        fi
        if [ -f "$ODOO_ACTIVE/queue_job/__manifest__.py" ]; then
            if grep -qE '^server_wide_modules = .*queue_job' "$ODOO_STACK_DIR/odoo.conf"; then
                check_result ok "queue_job caricato all'avvio (server_wide_modules)"
            else
                check_result "$sev_prod" "queue_job è attivo ma non è in server_wide_modules: i job non vengono eseguiti"
            fi
        fi
    fi

    local mqtt_conf="$OPENMES_STACK_CONF_DIR/mosquitto/mosquitto.conf"
    if [ -f "$mqtt_conf" ]; then
        if grep -q '^allow_anonymous true' "$mqtt_conf"; then
            check_result "$sev_prod" "MQTT: accesso anonimo consentito"
        else
            check_result ok "MQTT: accesso solo con utente e password"
            check_file_private "$OPENMES_STACK_CONF_DIR/mosquitto/passwd" 077 "passwd di Mosquitto"
        fi
    fi

    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        local allowed=" 80/tcp 443/tcp 443/udp 1883/tcp " ports port name
        ports="$(published_ports)"
        if [ -z "$ports" ]; then
            check_result warn "nessun container dello stack in esecuzione: porte non verificate"
        fi
        while read -r name port; do
            [ -n "$name" ] || continue
            if [[ "$allowed" == *" $port "* ]]; then
                check_result ok "porta $port pubblicata da $name"
            else
                check_result "$sev_prod" "porta $port pubblicata da $name (in produzione sono ammesse solo 80, 443, 1883)"
            fi
        done <<< "$ports"
    fi

    if check_repo_ownership; then
        check_result ok "repository degli script modificabile solo da root"
    elif is_prod; then
        CHECK_ERRORS=$((CHECK_ERRORS + 1))
    fi

    log ""
    if [ "$CHECK_ERRORS" -eq 0 ]; then
        ok "verifica completata: nessun errore"
    else
        warn "verifica completata: $CHECK_ERRORS errori"
        return 1
    fi
}
