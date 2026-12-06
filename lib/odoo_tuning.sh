# shellcheck shell=bash
# lib/odoo_tuning.sh — calcolo dei parametri di processo di Odoo (odoo.conf)
# dalle caratteristiche della macchina.
#
# Regole (fonti: documentazione di Odoo 18 "System configuration / Deploying",
# codice di Odoo 18, README di queue_job):
#   workers            (CPU × 2) + 1, limitato dalla RAM destinata a Odoo divisa
#                      per ~325 MB a worker (stima della documentazione: 80% di
#                      richieste leggere da 150 MB, 20% pesanti da 1 GB); minimo 2.
#                      Solo in prod: in test workers = 0 (un processo, senza proxy).
#   RAM per Odoo       RAM totale meno una riserva per sistema, PostgreSQL e
#                      OpenMES: la maggiore tra metà della RAM e 1 GB più la
#                      memoria usata ora dagli altri container × 1,5.
#   max_cron_threads   1 (documentazione: i cron consumano CPU).
#   limit_time_*       600 s di CPU, 1200 s reali (esempio della documentazione).
#   limit_request      8192 richieste per worker (esempio della documentazione).
#   limit_memory_*     valori predefiniti di Odoo, 2048/2560 MiB. Odoo misura la
#                      memoria VIRTUALE del worker (RLIMIT_AS, vms), non la RAM:
#                      i limiti non dipendono dalla RAM della macchina. Quelli più
#                      bassi dell'esempio della documentazione non bastano a
#                      installare la localizzazione italiana da un worker.
#   db_maxconn         connessioni di ogni processo di Odoo. In test (un solo
#                      processo) il predefinito di Odoo, 64: in quella modalità
#                      Odoo avvia (db_maxconn − cron) / 2 thread HTTP. Con i
#                      worker, 8: un worker serve una richiesta alla volta e
#                      Odoo stesso stima circa 2 cursori per richiesta.
#   db_maxconn_gevent  connessioni del processo gevent (websocket): 32, perché
#                      serve molte connessioni insieme (Odoo prevede l'errore
#                      "pool pieno" nell'invio delle notifiche).
#   PostgreSQL         max_connections = processi HTTP/cron/principale × db_maxconn
#                      + db_maxconn_gevent + 3 (riservate al superuser) + 15 (per
#                      OpenMES), arrotondato alla decina; mai meno di 100 (il
#                      predefinito). Viene applicato al container dello stack.
#                      Se PG_MAX_CONNECTIONS è fissato più basso, db_maxconn si
#                      riduce per starci (minimo 4).
#   queue_job          capacità del canale root: un quarto dei worker, minimo 1,
#                      così la maggior parte dei worker resta agli utenti.
#
# Ingressi facoltativi (per simulare un'altra macchina o forzare un valore):
#   ODOO_TUNE_CPU, ODOO_TUNE_RAM_MB, ODOO_TUNE_ODOO_RAM_MB
# I parametri già impostati (ODOO_WORKERS, ODOO_DB_MAXCONN, PG_MAX_CONNECTIONS,
# ...) non vengono ricalcolati: hanno sempre la precedenza.
#
# Richiede STACK_MODE e ODOO_CONTAINER (lib/stack/config.sh) e le funzioni di
# lib/common.sh.

TUNE_MB_PER_WORKER=325
TUNE_PG_RESERVED=3       # superuser_reserved_connections predefinito di PostgreSQL
TUNE_PG_OTHERS=15        # connessioni lasciate a OpenMES (backend, coda, listener, reverb)
TUNE_DB_HTTP=8           # db_maxconn di un worker HTTP o cron
TUNE_DB_GEVENT=32        # db_maxconn_gevent del processo websocket
TUNE_DB_THREADED=64      # db_maxconn in test (un processo), predefinito di Odoo
TUNE_VARS="ODOO_WORKERS ODOO_MAX_CRON_THREADS ODOO_LIMIT_TIME_CPU ODOO_LIMIT_TIME_REAL
ODOO_LIMIT_REQUEST ODOO_LIMIT_MEMORY_SOFT ODOO_LIMIT_MEMORY_HARD ODOO_DB_MAXCONN
ODOO_DB_MAXCONN_GEVENT PG_MAX_CONNECTIONS"

#######################################
# Somma la memoria usata dai container in esecuzione, escluso Odoo.
# Globali:
#   ODOO_CONTAINER
# Output:
#   i MB su stdout; niente se Docker non è raggiungibile
#######################################
tune_other_containers_mb() {
    command -v docker >/dev/null 2>&1 || return 0
    docker stats --no-stream --format '{{.Name}} {{.MemUsage}}' 2>/dev/null | awk -v skip="$ODOO_CONTAINER" '
        $1 == skip { next }
        { v = $2; u = v; gsub(/[0-9.]/, "", u); sub(/[A-Za-z]+$/, "", v)
          f = (u == "GiB") ? 1024 : (u == "MiB") ? 1 : (u == "KiB") ? 1 / 1024 : (u == "B") ? 1 / 1048576 : 0
          t += v * f; n++ }
        END { if (n) printf "%d\n", t }'
}

#######################################
# Riconosce la memoria dinamica (balloon) di Hyper-V, KVM o VMware: con questa
# la RAM vista dal sistema cambia nel tempo.
# Output:
#   il nome del driver su stdout, niente se assente
#######################################
tune_balloon_driver() {
    local d
    for d in hv_balloon virtio_balloon vmw_balloon; do
        if [ -d "/sys/module/$d" ]; then
            echo "$d"
            return 0
        fi
    done
}

#######################################
# Legge le caratteristiche della macchina, rispettando gli ingressi ODOO_TUNE_*.
# Globali (impostate):
#   TUNE_CPU, TUNE_RAM_MB, TUNE_OTHERS_MB, TUNE_ODOO_RAM_MB, TUNE_BALLOON e
#   TUNE_SRC_* (da dove viene ogni valore)
#######################################
tune_read_machine() {
    TUNE_CPU="${ODOO_TUNE_CPU:-$(nproc)}"
    TUNE_SRC_CPU="${ODOO_TUNE_CPU:+ODOO_TUNE_CPU}"; : "${TUNE_SRC_CPU:=nproc}"
    TUNE_RAM_MB="${ODOO_TUNE_RAM_MB:-$(awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo)}"
    TUNE_SRC_RAM="${ODOO_TUNE_RAM_MB:+ODOO_TUNE_RAM_MB}"; : "${TUNE_SRC_RAM:=/proc/meminfo}"
    TUNE_BALLOON="$(tune_balloon_driver)"
    TUNE_OTHERS_MB="$(tune_other_containers_mb)"

    if [ -n "${ODOO_TUNE_ODOO_RAM_MB:-}" ]; then
        TUNE_ODOO_RAM_MB="$ODOO_TUNE_ODOO_RAM_MB"
        TUNE_SRC_ODOO_RAM="ODOO_TUNE_ODOO_RAM_MB"
    else
        local half=$((TUNE_RAM_MB / 2)) measured=0
        if [ -n "$TUNE_OTHERS_MB" ]; then measured=$((1024 + TUNE_OTHERS_MB * 3 / 2)); fi
        local reserve=$(( half > measured ? half : measured ))
        TUNE_ODOO_RAM_MB=$(( TUNE_RAM_MB - reserve ))
        if [ -n "$TUNE_OTHERS_MB" ] && [ "$measured" -gt "$half" ]; then
            TUNE_SRC_ODOO_RAM="RAM − (1 GB + altri container ${TUNE_OTHERS_MB} MB × 1,5)"
        else
            TUNE_SRC_ODOO_RAM="metà della RAM"
        fi
        [ "$TUNE_ODOO_RAM_MB" -gt 0 ] || TUNE_ODOO_RAM_MB=0
    fi

    local var
    for var in TUNE_CPU TUNE_RAM_MB TUNE_ODOO_RAM_MB; do
        [[ "${!var}" =~ ^[0-9]+$ ]] || die "valore non valido per ${var#TUNE_}: '${!var}'"
    done
    [ "$TUNE_CPU" -ge 1 ] || die "numero di CPU non valido: $TUNE_CPU"
}

#######################################
# Calcola i parametri non ancora impostati. Va chiamata dopo tune_read_machine.
# Globali (impostate se vuote):
#   le variabili di TUNE_VARS e ODOO_QUEUE_JOB_CHANNELS
#   TUNE_WORKERS_CPU, TUNE_WORKERS_RAM, TUNE_HTTP_PROCS, TUNE_PG_NEEDED
#   (per il resoconto)
# Esce:
#   con codice 1 se un valore impostato non è valido
#######################################
tune_compute() {
    local var
    for var in $TUNE_VARS; do
        [ -z "${!var:-}" ] || [[ "${!var}" =~ ^[0-9]+$ ]] \
            || die "$var deve essere un numero intero (trovato: '${!var}')"
    done

    TUNE_WORKERS_CPU=$((TUNE_CPU * 2 + 1))
    TUNE_WORKERS_RAM=$((TUNE_ODOO_RAM_MB / TUNE_MB_PER_WORKER))
    if [ -z "${ODOO_WORKERS:-}" ]; then
        if [ "$STACK_MODE" = prod ]; then
            local n=$(( TUNE_WORKERS_CPU < TUNE_WORKERS_RAM ? TUNE_WORKERS_CPU : TUNE_WORKERS_RAM ))
            ODOO_WORKERS=$(( n < 2 ? 2 : n ))
        else
            ODOO_WORKERS=0
        fi
    fi
    : "${ODOO_MAX_CRON_THREADS:=1}"
    : "${ODOO_LIMIT_TIME_CPU:=600}"
    : "${ODOO_LIMIT_TIME_REAL:=1200}"
    : "${ODOO_LIMIT_REQUEST:=8192}"
    : "${ODOO_LIMIT_MEMORY_SOFT:=2147483648}"
    : "${ODOO_LIMIT_MEMORY_HARD:=2684354560}"

    # Connessioni: processi che usano db_maxconn e il processo gevent.
    local gevent http
    if [ "$ODOO_WORKERS" -gt 0 ]; then
        TUNE_HTTP_PROCS=$((ODOO_WORKERS + ODOO_MAX_CRON_THREADS + 1))
        gevent="${ODOO_DB_MAXCONN_GEVENT:-$TUNE_DB_GEVENT}"
        http="${ODOO_DB_MAXCONN:-$TUNE_DB_HTTP}"
    else
        TUNE_HTTP_PROCS=1
        gevent=0
        http="${ODOO_DB_MAXCONN:-$TUNE_DB_THREADED}"
    fi
    TUNE_PG_NEEDED=$((TUNE_HTTP_PROCS * http + gevent + TUNE_PG_RESERVED + TUNE_PG_OTHERS))
    if [ -z "${PG_MAX_CONNECTIONS:-}" ]; then
        local pg=$(( (TUNE_PG_NEEDED + 9) / 10 * 10 ))
        PG_MAX_CONNECTIONS=$(( pg < 100 ? 100 : pg ))
    elif [ -z "${ODOO_DB_MAXCONN:-}" ] && [ "$TUNE_PG_NEEDED" -gt "$PG_MAX_CONNECTIONS" ]; then
        # max_connections fissato più basso: si riduce db_maxconn per starci.
        http=$(( (PG_MAX_CONNECTIONS - gevent - TUNE_PG_RESERVED - TUNE_PG_OTHERS) / TUNE_HTTP_PROCS ))
        (( http < 4 )) && http=4
        TUNE_PG_NEEDED=$((TUNE_HTTP_PROCS * http + gevent + TUNE_PG_RESERVED + TUNE_PG_OTHERS))
    fi
    : "${ODOO_DB_MAXCONN:=$http}"
    # Con workers = 0 il processo gevent non esiste: si scrive comunque il valore.
    if [ "$gevent" -eq 0 ]; then gevent=$TUNE_DB_GEVENT; fi
    : "${ODOO_DB_MAXCONN_GEVENT:=$gevent}"

    if [ -z "${ODOO_QUEUE_JOB_CHANNELS:-}" ]; then
        local cap=$((ODOO_WORKERS / 4))
        ODOO_QUEUE_JOB_CHANNELS="root:$(( cap < 1 ? 1 : cap ))"
    fi

    [ "$ODOO_LIMIT_MEMORY_SOFT" -le "$ODOO_LIMIT_MEMORY_HARD" ] \
        || die "ODOO_LIMIT_MEMORY_SOFT deve essere minore o uguale a ODOO_LIMIT_MEMORY_HARD"
    [[ "$ODOO_QUEUE_JOB_CHANNELS" =~ ^[a-z0-9_.]+:[0-9]+(,[a-z0-9_.]+:[0-9]+)*$ ]] \
        || die "ODOO_QUEUE_JOB_CHANNELS non valido (es. root:2): '$ODOO_QUEUE_JOB_CHANNELS'"
}

#######################################
# Legge la macchina e calcola i parametri, una sola volta per esecuzione.
#######################################
resolve_odoo_tuning() {
    [ -n "${TUNE_RESOLVED:-}" ] && return 0
    tune_read_machine
    tune_compute
    TUNE_RESOLVED=1
}

#######################################
# Avvisi sui valori letti o calcolati (memoria dinamica, RAM scarsa, pochi
# slot di PostgreSQL). Scrive su stderr tramite warn.
#######################################
tune_warnings() {
    if [ -n "$TUNE_BALLOON" ] && [ -z "${ODOO_TUNE_RAM_MB:-}" ]; then
        warn "memoria dinamica attiva ($TUNE_BALLOON): la RAM vista ora (${TUNE_RAM_MB} MB) cambia nel tempo. In produzione assegna alla VM RAM fissa, oppure imposta ODOO_TUNE_RAM_MB alla RAM minima garantita"
    fi
    if [ "$STACK_MODE" = prod ] && [ "$TUNE_WORKERS_RAM" -lt 2 ]; then
        warn "RAM per Odoo (${TUNE_ODOO_RAM_MB} MB) sotto i 2 worker stimati: Odoo partirà con 2 worker ma la VM rischia di esaurire la memoria"
    fi
    if [ "$TUNE_PG_NEEDED" -gt "$PG_MAX_CONNECTIONS" ]; then
        warn "servono fino a $TUNE_PG_NEEDED connessioni a PostgreSQL ma PG_MAX_CONNECTIONS è $PG_MAX_CONNECTIONS: alzalo oppure riduci ODOO_WORKERS o ODOO_DB_MAXCONN"
    fi
}

#######################################
# Stampa il resoconto: caratteristiche lette, parametri e regola applicata.
#######################################
tune_report() {
    local mem_soft=$((ODOO_LIMIT_MEMORY_SOFT / 1048576)) mem_hard=$((ODOO_LIMIT_MEMORY_HARD / 1048576))
    cat <<EOF
Macchina
  CPU                  $TUNE_CPU  ($TUNE_SRC_CPU)
  RAM                  $TUNE_RAM_MB MB  ($TUNE_SRC_RAM)${TUNE_BALLOON:+  — memoria dinamica: $TUNE_BALLOON}
  altri container      ${TUNE_OTHERS_MB:-non misurabili} MB in uso
  RAM per Odoo         $TUNE_ODOO_RAM_MB MB  ($TUNE_SRC_ODOO_RAM)

Parametri di odoo.conf (modalità $STACK_MODE)
  workers              $ODOO_WORKERS  (CPU: $TUNE_WORKERS_CPU, RAM: $TUNE_WORKERS_RAM a ${TUNE_MB_PER_WORKER} MB$( [ "$STACK_MODE" = prod ] || echo '; in test sempre 0'))
  max_cron_threads     $ODOO_MAX_CRON_THREADS
  limit_time_cpu       $ODOO_LIMIT_TIME_CPU s
  limit_time_real      $ODOO_LIMIT_TIME_REAL s
  limit_request        $ODOO_LIMIT_REQUEST
  limit_memory_soft    $ODOO_LIMIT_MEMORY_SOFT  (${mem_soft} MiB, memoria virtuale)
  limit_memory_hard    $ODOO_LIMIT_MEMORY_HARD  (${mem_hard} MiB, memoria virtuale)
  db_maxconn           $ODOO_DB_MAXCONN  (per processo; $TUNE_HTTP_PROCS processi HTTP/cron/principale)
  db_maxconn_gevent    $ODOO_DB_MAXCONN_GEVENT$( [ "$ODOO_WORKERS" -gt 0 ] || echo '  (non usato con workers = 0)')
  [queue_job] channels $ODOO_QUEUE_JOB_CHANNELS

PostgreSQL
  max_connections      $PG_MAX_CONNECTIONS  (servono fino a $TUNE_PG_NEEDED, comprese 3 del superuser e 15 per OpenMES)
EOF
}

#######################################
# Stampa i parametri come righe VAR=valore, da copiare in stack.conf per
# fissarli (non verranno più ricalcolati).
#######################################
tune_print_env() {
    local var
    for var in $TUNE_VARS ODOO_QUEUE_JOB_CHANNELS; do
        printf '%s=%s\n' "$var" "${!var}"
    done
}

#######################################
# Stampa i parametri nella sintassi di odoo.conf (max_connections di
# PostgreSQL non è in odoo.conf: vedi il resoconto o --env).
#######################################
tune_print_conf() {
    cat <<EOF
workers = $ODOO_WORKERS
max_cron_threads = $ODOO_MAX_CRON_THREADS
limit_time_cpu = $ODOO_LIMIT_TIME_CPU
limit_time_real = $ODOO_LIMIT_TIME_REAL
limit_request = $ODOO_LIMIT_REQUEST
limit_memory_soft = $ODOO_LIMIT_MEMORY_SOFT
limit_memory_hard = $ODOO_LIMIT_MEMORY_HARD
db_maxconn = $ODOO_DB_MAXCONN
db_maxconn_gevent = $ODOO_DB_MAXCONN_GEVENT

[queue_job]
channels = $ODOO_QUEUE_JOB_CHANNELS
EOF
}
