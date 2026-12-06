# shellcheck shell=bash
# lib/stack/config.sh — configurazione di stack.sh.
#
# Le variabili assegnate con ": ${VAR:=default}" si possono sovrascrivere
# dall'ambiente, per esempio: sudo ODOO_PORT=8070 ./stack.sh install
# Le altre derivano da queste e non vanno modificate dall'esterno.
#
# Richiede che STACK_ROOT (cartella del repository) sia già impostata.

# ── Sovrascrivibili da ambiente ──────────────────────────────────────────────
: "${STACK_DIR:=/opt/stack}"                                  # cartella di lavoro dello stack
: "${OPENMES_DIR:=/opt/openmes}"                              # clone del repository OpenMES
: "${OPENMES_REPO:=https://github.com/feaerfiundin/OpenMes.git}"  # repository da cui compilare OpenMES (fork di Mes-Open/OpenMes)
: "${OPENMES_BRANCH:=develop-it}"                             # branch di OPENMES_REPO da compilare
: "${OPENMES_HTTP_PORT:=8080}"
: "${OPENMES_HTTPS_PORT:=8443}"
: "${ODOO_VERSION:=18.0}"
: "${ODOO_PORT:=8069}"

# ── Utente e cartelle dei moduli Odoo ────────────────────────────────────────
ODOO_USER=odoo
ODOO_HOME=/home/odoo
ODOO_ADDONS="$ODOO_HOME/addons"
ODOO_REPOS_GIT="$ODOO_ADDONS/repos_git"              # repository git (OCA e altri)
ODOO_REPOS_APPS="$ODOO_ADDONS/repos_apps"            # moduli già estratti da apps.odoo.com
ODOO_ACTIVE="$ODOO_ADDONS/active"                    # unica cartella letta da Odoo: solo link
ODOO_LIST="$ODOO_ADDONS/modules.txt"                 # moduli richiesti (input)
ODOO_REVIEW="$ODOO_ADDONS/da_revisionare.txt"        # moduli non trovati
ODOO_MISSING="$ODOO_ADDONS/dipendenze_mancanti.txt"  # moduli con dipendenze non disponibili

# ── Immagini e file generati ─────────────────────────────────────────────────
ODOO_BASE_IMAGE="odoo:${ODOO_VERSION}"
ODOO_IMAGE="stack-odoo:${ODOO_VERSION}"     # immagine derivata: base + librerie Python dei moduli
ODOO_STACK_DIR="$STACK_DIR/odoo"            # compose, Dockerfile, odoo.conf, requirements.txt
ODOO_CORE_LIST="$ODOO_STACK_DIR/core_modules.txt"
POSTGRES_STACK_DIR="$STACK_DIR/postgres"

# ── File del repository ──────────────────────────────────────────────────────
TEMPLATES_DIR="$STACK_ROOT/templates"
RESOLVER="$STACK_ROOT/tools/resolve_addons.py"

# Repository OCA clonati in repos_git all'installazione (la cartella prende il nome del repository).
OCA_REPOS=(OCA/web OCA/server-tools)

# Nomi dei container, usati da più moduli.
PG_CONTAINER=stack-postgres
ODOO_CONTAINER=stack-odoo
