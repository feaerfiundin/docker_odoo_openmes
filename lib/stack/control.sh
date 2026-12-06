# shellcheck shell=bash
# lib/stack/control.sh — comandi di controllo dello stack: preparazione,
# stato, arresto, riepilogo.

#######################################
# Controlli comuni a `install` e `all`, prima di toccare qualsiasi cosa:
# modalità invariata e configurazione di produzione valida. Le password si
# caricano dopo install_base (load_secrets), che garantisce python3.
#######################################
stack_preflight() {
    check_mode_unchanged
    validate_prod_config
    if ! is_prod && [ "${ODOO_WORKERS:-0}" -gt 0 ]; then
        warn "test con ODOO_WORKERS=$ODOO_WORKERS: senza il proxy di produzione /websocket non raggiunge la porta $ODOO_GEVENT_PORT, quindi notifiche e chat in tempo reale di Odoo non funzionano"
    fi
    if is_prod; then
        check_repo_ownership || true
    fi
}

#######################################
# Operazioni finali comuni a `install` e `all`: registra la modalità e, in
# prod, esegue la verifica di sicurezza.
# Argomenti:
#   $1 - percorso con cui è stato lanciato lo script (per il riepilogo)
#######################################
stack_finish() {
    record_mode
    stack_summary "$1"
    if is_prod; then
        security_check || warn "correggi gli errori segnalati sopra, poi verifica con: sudo $1 check"
    fi
}

#######################################
# `status`: mostra i container dello stack con stato e porte.
#######################################
stack_status() {
    docker ps --filter "name=stack-" --filter "name=openmes-" \
        --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
}

#######################################
# `down`: ferma il proxy, OpenMES, Odoo e PostgreSQL, in quest'ordine.
# I volumi con i dati restano. Un servizio già fermo o assente non è un errore.
#######################################
stack_down() {
    if [ -f "$PROXY_STACK_DIR/docker-compose.yml" ]; then
        proxy_compose down || true
    fi
    openmes_compose --profile connectivity down || true
    odoo_compose down || true
    pg_compose down || true
    ok "stack fermato (i volumi con i dati sono conservati)"
}

#######################################
# Stampa il riepilogo finale di `install`: indirizzi, utenti e cartelle.
# In test mostra anche le password (sono quelle note); in prod indica solo
# dove trovarle.
# Argomenti:
#   $1 - percorso con cui è stato lanciato stack.sh, mostrato nei comandi
# Output:
#   il riepilogo su stdout
#######################################
stack_summary() {
    if is_prod; then stack_summary_prod "$1"; else stack_summary_test "$1"; fi
}

#######################################
# Riepilogo della modalità test (credenziali note).
# Argomenti:
#   $1 - percorso con cui è stato lanciato stack.sh
#######################################
stack_summary_test() {
    local self="$1" ip
    ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
    ip="${ip:-localhost}"
    cat <<EOF

════════════════════════════════════════════════════════════════════
 AMBIENTE DI TEST PRONTO  (IP della VM: $ip)
════════════════════════════════════════════════════════════════════
 Odoo 18        http://$ip:${ODOO_PORT}        login: ${ODOO_ADMIN_LOGIN} / ${ODOO_ADMIN_PASSWORD}   (master password: ${ODOO_MASTER_PASSWORD})
 OpenMES        http://$ip:${OPENMES_HTTP_PORT}        login: ${OPENMES_ADMIN_USER} / ${OPENMES_ADMIN_PASSWORD}
                https://$ip:${OPENMES_HTTPS_PORT}       (certificato interno, avviso da accettare)
 PostgreSQL 17  $ip:5432   superuser postgres/${PG_SUPER_PASSWORD}
                db odoo    → odoo / ${PG_ODOO_PASSWORD}
                db openmes → openmes / ${PG_OPENMES_PASSWORD}
 MQTT (test)    host mosquitto:1883 (interno) · $ip:1883 · WebSocket $ip:9001
                In OpenMES: Admin → Connettività → MQTT → broker_host = mosquitto

 Moduli Odoo:   lista          $ODOO_LIST
                git           $ODOO_REPOS_GIT   (vince sempre)
                apps.odoo.com $ODOO_REPOS_APPS  (moduli già estratti)
                attivi        $ODOO_ACTIVE      (solo link)
                revisione     $ODOO_REVIEW
                dipendenze    $ODOO_MISSING
                uso:          sudo $self addon sync

 Utente 'odoo'  home $ODOO_HOME, nessun login (shell nologin, SSH negato)
 Stato:         sudo $self status
════════════════════════════════════════════════════════════════════
EOF
}

#######################################
# Riepilogo della modalità produzione: nessuna password a video.
# Argomenti:
#   $1 - percorso con cui è stato lanciato stack.sh
#######################################
stack_summary_prod() {
    local self="$1"
    cat <<EOF

════════════════════════════════════════════════════════════════════
 PRODUZIONE PRONTA
════════════════════════════════════════════════════════════════════
 Odoo 18        https://${ODOO_DOMAIN}       utente: ${ODOO_ADMIN_LOGIN}
 OpenMES        https://${OPENMES_DOMAIN}    utente: ${OPENMES_ADMIN_USER}
 MQTT           ${OPENMES_DOMAIN}:1883 (senza TLS)   utenti: ${MQTT_DEVICE_USER} (macchine), ${MQTT_OPENMES_USER} (OpenMES)
                In OpenMES: Admin → Connettività → MQTT → broker_host = mosquitto,
                utente ${MQTT_OPENMES_USER} e relativa password
 PostgreSQL 17  non esposto: sudo docker exec -it ${PG_CONTAINER} psql -U postgres
 Odoo           ${ODOO_WORKERS} worker + gevent (porta ${ODOO_GEVENT_PORT}, /websocket via Caddy),
                server_wide_modules = $(odoo_server_wide_modules)

 Password:      $SECRETS_FILE  (solo root; conservane una copia in un luogo sicuro)
                Per cambiarne una: modifica il file e rilancia l'installazione.
                L'admin di OpenMES viene creato solo al primo avvio: dopo, la
                sua password si cambia dall'interfaccia di OpenMES.

 Certificati:   Let's Encrypt, automatici (servono DNS dei due domini verso questa
                VM e porte 80/443 raggiungibili da Internet)
 Verifica:      sudo $self check
 Moduli Odoo:   sudo $self addon sync   (lista: $ODOO_LIST)
════════════════════════════════════════════════════════════════════
EOF
}
