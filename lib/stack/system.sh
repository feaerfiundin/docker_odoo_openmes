# shellcheck shell=bash
# lib/stack/system.sh — preparazione dell'host: pacchetti, Docker, utente odoo, rete Docker.

#######################################
# Installa i pacchetti di base, Docker e il plugin docker compose, se mancano.
# Docker viene installato con lo script ufficiale get.docker.com.
# Output:
#   le versioni di Docker e docker compose installate
#######################################
install_base() {
    step "Pacchetti di base e Docker"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq ca-certificates curl git python3 >/dev/null
    if ! command -v docker >/dev/null 2>&1; then
        curl -fsSL https://get.docker.com | sh
    fi
    if ! docker compose version >/dev/null 2>&1; then
        apt-get install -y -qq docker-compose-plugin >/dev/null
    fi
    systemctl enable --now docker >/dev/null 2>&1 || true
    ok "Docker $(docker --version | awk '{print $3}' | tr -d ,) · $(docker compose version --short)"
}

#######################################
# Crea o aggiorna l'utente di sistema che possiede i moduli Odoo.
# L'utente ha una home propria ma non può fare login: shell nologin,
# password bloccata e DenyUsers in sshd. Crea anche le cartelle dei moduli.
# Globali:
#   ODOO_USER, ODOO_HOME, ODOO_ADDONS, ODOO_REPOS_GIT, ODOO_REPOS_APPS, ODOO_ACTIVE
#######################################
setup_odoo_user() {
    step "Utente di sistema '$ODOO_USER' (home propria, nessun login)"
    if ! user_exists "$ODOO_USER"; then
        useradd --create-home --home-dir "$ODOO_HOME" --shell /usr/sbin/nologin "$ODOO_USER"
    fi
    usermod --shell /usr/sbin/nologin "$ODOO_USER"
    passwd -l "$ODOO_USER" >/dev/null 2>&1 || true
    chown "$ODOO_USER:$ODOO_USER" "$ODOO_HOME"
    chmod 750 "$ODOO_HOME"
    migrate_addons_layout
    install -d -o "$ODOO_USER" -g "$ODOO_USER" -m 755 \
        "$ODOO_ADDONS" "$ODOO_REPOS_GIT" "$ODOO_REPOS_APPS" "$ODOO_ACTIVE"
    deny_ssh_login "$ODOO_USER"
    ok "utente $ODOO_USER pronto, home $ODOO_HOME"
}

#######################################
# Migra il vecchio layout addons/repos al nuovo addons/repos_git.
# Non fa nulla se la vecchia cartella non c'è o se la nuova esiste già.
# Globali:
#   ODOO_ADDONS, ODOO_REPOS_GIT
#######################################
migrate_addons_layout() {
    if [ -d "$ODOO_ADDONS/repos" ] && [ ! -e "$ODOO_REPOS_GIT" ]; then
        mv "$ODOO_ADDONS/repos" "$ODOO_REPOS_GIT"
        warn "migrato $ODOO_ADDONS/repos → repos_git"
    fi
}

#######################################
# Impedisce a un utente l'accesso SSH, anche se gli venisse assegnata una chiave.
# Scrive un file in /etc/ssh/sshd_config.d e ricarica sshd se la
# configurazione è valida.
# Argomenti:
#   $1 - nome utente
#######################################
deny_ssh_login() {
    local user="$1"
    install -d -m 755 /etc/ssh/sshd_config.d
    printf 'DenyUsers %s\n' "$user" > "/etc/ssh/sshd_config.d/90-deny-$user.conf"
    if sshd -t 2>/dev/null; then
        systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true
    else
        warn "sshd -t ha segnalato errori: controlla la configurazione SSH"
    fi
}

#######################################
# Crea la rete Docker "stack" condivisa da PostgreSQL, Odoo e OpenMES, se manca.
#######################################
ensure_network() {
    docker network inspect stack >/dev/null 2>&1 || docker network create stack >/dev/null
    ok "rete docker 'stack'"
}
