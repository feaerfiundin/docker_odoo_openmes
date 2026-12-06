# shellcheck shell=bash
# lib/stack/config.sh — configurazione di stack.sh.
#
# Ordine di precedenza, dal più forte al più debole:
#   1. variabili d'ambiente      sudo ODOO_PORT=8070 ./stack.sh install
#   2. file di configurazione    /etc/stack/stack.conf (o STACK_CONF)
#   3. valori predefiniti qui sotto, che dipendono da STACK_MODE
# Le variabili senza ": ${VAR:=default}" derivano dalle altre e non vanno
# modificate dall'esterno.
#
# Richiede che STACK_ROOT (cartella del repository) sia già impostata.

# ── File di configurazione ───────────────────────────────────────────────────
# Il file viene letto solo se appartiene a root e non è scrivibile da altri,
# perché viene eseguito con i privilegi di root. Le variabili già presenti
# nell'ambiente hanno la precedenza su quelle del file.
: "${STACK_CONF:=/etc/stack/stack.conf}"
if [ -f "$STACK_CONF" ]; then
    if [ "$(stat -c '%u' "$STACK_CONF")" != 0 ] || [ -n "$(find "$STACK_CONF" -perm /022)" ]; then
        die "$STACK_CONF deve appartenere a root e non essere scrivibile da altri (chmod 600)"
    fi
    _stack_env="$(export -p | grep -v '^declare -[a-zA-Z]*r' || true)"
    # shellcheck source=/dev/null
    source "$STACK_CONF"
    eval "$_stack_env"
    unset _stack_env
fi

# ── Modalità ─────────────────────────────────────────────────────────────────
# test: credenziali semplici e note, porte aperte per comodità (come prima).
# prod: password casuali in /etc/stack/secrets.env, HTTPS con Let's Encrypt
#       tramite Caddy, PostgreSQL non esposto, MQTT con utente e password.
: "${STACK_MODE:=test}"
case "$STACK_MODE" in
    test|prod) ;;
    *) die "STACK_MODE deve essere test o prod (trovato: '$STACK_MODE')" ;;
esac

# ── Sovrascrivibili ──────────────────────────────────────────────────────────
: "${STACK_DIR:=/opt/stack}"                                  # cartella di lavoro dello stack
: "${OPENMES_DIR:=/opt/openmes}"                              # clone del repository OpenMES
: "${OPENMES_REPO:=https://github.com/feaerfiundin/OpenMes.git}"  # repository da cui compilare OpenMES (fork di Mes-Open/OpenMes)
: "${OPENMES_BRANCH:=develop-it}"                             # branch di OPENMES_REPO da compilare
: "${OPENMES_HTTP_PORT:=8080}"                                # solo test: porta HTTP del Caddy di OpenMES
: "${OPENMES_HTTPS_PORT:=8443}"                               # solo test: porta HTTPS del Caddy di OpenMES
: "${ODOO_VERSION:=18.0}"
: "${ODOO_PORT:=8069}"                                        # solo test: porta pubblicata di Odoo

# Solo prod: domini pubblici e indirizzo per Let's Encrypt (obbligatori).
: "${ODOO_DOMAIN:=}"
: "${OPENMES_DOMAIN:=}"
: "${ACME_EMAIL:=}"

# Nomi utente. In test restano quelli storici, in prod sono meno prevedibili.
# Le password non si impostano qui: vedi lib/stack/secrets.sh.
if [ "$STACK_MODE" = prod ]; then
    : "${ODOO_ADMIN_LOGIN:=odooadmin}"
    : "${OPENMES_ADMIN_USER:=mesadmin}"
    : "${OPENMES_ADMIN_EMAIL:=admin@${OPENMES_DOMAIN:-localhost}}"
else
    : "${ODOO_ADMIN_LOGIN:=odoo}"
    : "${OPENMES_ADMIN_USER:=openmes}"
    : "${OPENMES_ADMIN_EMAIL:=openmes@test.local}"
fi
: "${MQTT_OPENMES_USER:=openmes}"    # solo prod: utente MQTT del listener di OpenMES
: "${MQTT_DEVICE_USER:=macchine}"    # solo prod: utente MQTT di macchine e PLC

# ── Processi di Odoo ─────────────────────────────────────────────────────────
# prod: modalità multiprocesso (workers > 0), come raccomanda la documentazione
# di Odoo per la produzione; il websocket è servito dal worker gevent sulla
# porta ODOO_GEVENT_PORT e Caddy gli instrada /websocket.
# test: un solo processo (workers = 0), HTTP e websocket sulla porta 8069 senza
# proxy. queue_job funziona anche così (lo dice il suo README), ma non in
# produzione.
# Numero di worker predefinito in prod: la regola della documentazione di Odoo,
# (CPU * 2) + 1, limitata dalla RAM: metà della memoria della VM per Odoo (il
# resto serve a PostgreSQL e OpenMES), ~325 MB a worker secondo la stima della
# documentazione (80% richieste leggere da 150 MB, 20% pesanti da 1 GB).
default_odoo_workers() {
    local cpu mem_mb by_cpu by_ram
    cpu="$(nproc)"
    mem_mb="$(awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo)"
    by_cpu=$((cpu * 2 + 1))
    by_ram=$((mem_mb / 2 / 325))
    local n=$(( by_cpu < by_ram ? by_cpu : by_ram ))
    echo $(( n < 2 ? 2 : n ))
}
if [ "$STACK_MODE" = prod ]; then
    : "${ODOO_WORKERS:=$(default_odoo_workers)}"
else
    : "${ODOO_WORKERS:=0}"
fi
: "${ODOO_MAX_CRON_THREADS:=1}"           # documentazione Odoo: i cron usano CPU, 1 basta
: "${ODOO_LIMIT_TIME_CPU:=600}"           # secondi di CPU per richiesta (esempio della documentazione)
: "${ODOO_LIMIT_TIME_REAL:=1200}"         # secondi reali per richiesta (esempio della documentazione)
# Memoria per worker: si tengono i valori predefiniti di Odoo (2048/2560 MiB)
# invece di quelli più bassi dell'esempio della documentazione (600 MiB/1,6 GiB),
# perché l'installazione dei moduli dall'interfaccia (startup_setup) gira in un
# worker e con la localizzazione italiana supera facilmente i 600 MiB.
: "${ODOO_LIMIT_MEMORY_SOFT:=2147483648}"
: "${ODOO_LIMIT_MEMORY_HARD:=2684354560}"
: "${ODOO_QUEUE_JOB_CHANNELS:=root:2}"    # job di queue_job eseguiti insieme
ODOO_GEVENT_PORT=8072                     # porta del worker gevent (predefinita di Odoo 18)
for _var in ODOO_WORKERS ODOO_MAX_CRON_THREADS ODOO_LIMIT_TIME_CPU ODOO_LIMIT_TIME_REAL \
            ODOO_LIMIT_MEMORY_SOFT ODOO_LIMIT_MEMORY_HARD; do
    [[ "${!_var}" =~ ^[0-9]+$ ]] || die "$_var deve essere un numero intero (trovato: '${!_var}')"
done
unset _var
[[ "$ODOO_QUEUE_JOB_CHANNELS" =~ ^[a-z0-9_.]+:[0-9]+(,[a-z0-9_.]+:[0-9]+)*$ ]] \
    || die "ODOO_QUEUE_JOB_CHANNELS non valido (es. root:2): '$ODOO_QUEUE_JOB_CHANNELS'"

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
PROXY_STACK_DIR="$STACK_DIR/proxy"          # solo prod: Caddy davanti a Odoo e OpenMES
OPENMES_STACK_CONF_DIR="$OPENMES_DIR/stack" # configurazione di Mosquitto generata dallo stack
MODE_FILE="$STACK_DIR/.mode"                # modalità con cui lo stack è stato installato

# Segreti (solo prod): file di root, permessi 600.
SECRETS_FILE="${SECRETS_FILE:-/etc/stack/secrets.env}"

# ── File del repository ──────────────────────────────────────────────────────
TEMPLATES_DIR="$STACK_ROOT/templates"
RESOLVER="$STACK_ROOT/tools/resolve_addons.py"

# Repository OCA clonati in repos_git all'installazione (la cartella prende il nome del repository).
OCA_REPOS=(OCA/web OCA/server-tools)

# Nomi dei container, usati da più moduli.
PG_CONTAINER=stack-postgres
ODOO_CONTAINER=stack-odoo
PROXY_CONTAINER=stack-caddy
OPENMES_BACKEND_CONTAINER=openmes-backend
MOSQUITTO_CONTAINER=openmes-mosquitto

# UID/GID dell'utente mosquitto nell'immagine eclipse-mosquitto.
MOSQUITTO_UID=1883

# Gruppo di sistema dedicato che può leggere odoo.conf: viene aggiunto al
# container Odoo (group_add) e non deve avere membri sull'host. Non si usa
# il GID dell'utente del container, che sull'host può coincidere con un
# gruppo esistente (per esempio netdev) e renderebbe il file leggibile ai
# suoi membri.
ODOO_CONF_GROUP=stack-odoo-conf

#######################################
# Verifica se lo stack è in modalità produzione.
# Ritorna:
#   0 in prod, 1 in test
#######################################
is_prod() { [ "$STACK_MODE" = prod ]; }

#######################################
# Compone gli argomenti "-f" di docker compose per un progetto: il file base
# e, se esiste, l'overlay di test con lo stesso nome e suffisso .test.yml.
# L'overlay aggiunge ciò che serve solo in test (porte aperte, Caddy locale).
# Argomenti:
#   $1 - percorso del file compose base
# Output:
#   gli argomenti, uno per riga
#######################################
compose_file_args() {
    local base="$1" overlay="${1%.yml}.test.yml"
    printf '%s\n' -f "$base"
    if [ -f "$overlay" ]; then printf '%s\n' -f "$overlay"; fi
}

#######################################
# Genera l'overlay di test di un progetto compose, oppure lo rimuove in prod.
# Argomenti:
#   $1  - template dell'overlay
#   $2  - percorso del file compose base del progetto
#   $3… - variabili da sostituire nel template
#######################################
write_test_overlay() {
    local tpl="$1" base="$2"
    shift 2
    local overlay="${base%.yml}.test.yml"
    if is_prod; then
        rm -f "$overlay"
    else
        render_template "$tpl" "$overlay" "$@"
    fi
}
