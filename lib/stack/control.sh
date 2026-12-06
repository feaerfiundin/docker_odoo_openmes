# shellcheck shell=bash
# lib/stack/control.sh — comandi di controllo dello stack: stato, arresto, riepilogo.

#######################################
# `status`: mostra i container dello stack con stato e porte.
#######################################
stack_status() {
    docker ps --filter "name=stack-" --filter "name=openmes-" \
        --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
}

#######################################
# `down`: ferma OpenMES, Odoo e PostgreSQL, in quest'ordine.
# I volumi con i dati restano. Un servizio già fermo non è un errore.
#######################################
stack_down() {
    openmes_compose --profile connectivity down || true
    odoo_compose down || true
    pg_compose down || true
    ok "stack fermato (i volumi con i dati sono conservati)"
}

#######################################
# Stampa il riepilogo finale di `install`: indirizzi, credenziali e cartelle.
# Argomenti:
#   $1 - percorso con cui è stato lanciato stack.sh, mostrato nei comandi
# Output:
#   il riepilogo su stdout
#######################################
stack_summary() {
    local self="$1" ip
    ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
    ip="${ip:-localhost}"
    cat <<EOF

════════════════════════════════════════════════════════════════════
 AMBIENTE DI TEST PRONTO  (IP della VM: $ip)
════════════════════════════════════════════════════════════════════
 Odoo 18        http://$ip:${ODOO_PORT}        login: odoo / odoo   (master password: odoo)
 OpenMES        http://$ip:${OPENMES_HTTP_PORT}        login: openmes / openmes
                https://$ip:${OPENMES_HTTPS_PORT}       (certificato interno, avviso da accettare)
 PostgreSQL 17  $ip:5432   superuser postgres/postgres
                db odoo    → odoo / odoo
                db openmes → openmes / openmes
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
