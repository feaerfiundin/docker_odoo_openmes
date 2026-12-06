# shellcheck shell=bash
# lib/stack/proxy.sh — Caddy dello stack (solo prod): HTTPS pubblico con
# certificati Let's Encrypt per ODOO_DOMAIN e OPENMES_DOMAIN.
#
# Caddy raggiunge Odoo e OpenMES sulla rete Docker "stack" con i nomi dei
# container; nessuno dei due pubblica porte proprie.

#######################################
# Esegue docker compose sul progetto del proxy.
# Argomenti:
#   $@ - sottocomando e opzioni di docker compose
#######################################
proxy_compose() { docker compose -f "$PROXY_STACK_DIR/docker-compose.yml" "$@"; }

#######################################
# Genera Caddyfile e compose del proxy, controlla la sintassi del Caddyfile e
# avvia (o ricarica) Caddy. In test non fa nulla.
# Globali:
#   PROXY_STACK_DIR, TEMPLATES_DIR, ODOO_DOMAIN, OPENMES_DOMAIN, ACME_EMAIL
# Esce:
#   con codice 1 se il Caddyfile non è valido
#######################################
setup_proxy() {
    is_prod || return 0
    local dir="$PROXY_STACK_DIR" tpl="$TEMPLATES_DIR/proxy"
    step "Caddy (HTTPS per $ODOO_DOMAIN e $OPENMES_DOMAIN, porte 80/443)"
    mkdir -p "$dir"
    render_template "$tpl/Caddyfile" "$dir/Caddyfile" ACME_EMAIL ODOO_DOMAIN OPENMES_DOMAIN ODOO_GEVENT_PORT
    render_template "$tpl/docker-compose.yml" "$dir/docker-compose.yml"
    docker run --rm -v "$dir/Caddyfile:/etc/caddy/Caddyfile:ro" caddy:2-alpine \
        caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1 \
        || die "Caddyfile non valido: $dir/Caddyfile"
    proxy_compose up -d
    # Se il container era già attivo, ricarica la configurazione senza fermarlo.
    docker exec "$PROXY_CONTAINER" caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null 2>&1 || true
    ok "Caddy attivo: i certificati vengono richiesti a Let's Encrypt al primo avvio"
}
