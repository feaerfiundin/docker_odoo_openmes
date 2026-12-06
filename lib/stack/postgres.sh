# shellcheck shell=bash
# lib/stack/postgres.sh — PostgreSQL 17 condiviso (container stack-postgres).
#
# Il container non pubblica porte: Odoo e OpenMES lo raggiungono sulla rete
# Docker "stack". In test un overlay apre la porta 5432 a tutta la rete.
# La manutenzione si fa con: docker exec -it stack-postgres psql -U postgres

# Ruoli applicativi: per ognuno un database con lo stesso nome, di cui il
# ruolo è proprietario, e la variabile che ne contiene la password.
declare -A PG_APP_ROLES=(
    [odoo]=PG_ODOO_PASSWORD
    [openmes]=PG_OPENMES_PASSWORD
)

#######################################
# Esegue docker compose sul progetto di PostgreSQL (con l'overlay di test,
# se presente).
# Argomenti:
#   $@ - sottocomando e opzioni di docker compose
#######################################
pg_compose() {
    local args
    mapfile -t args < <(compose_file_args "$POSTGRES_STACK_DIR/docker-compose.yml")
    docker compose "${args[@]}" "$@"
}

#######################################
# Verifica che il container PostgreSQL risulti healthy.
# Ritorna:
#   0 se healthy, 1 altrimenti
#######################################
pg_healthy() {
    [ "$(docker inspect -f '{{.State.Health.Status}}' "$PG_CONTAINER" 2>/dev/null)" = healthy ]
}

#######################################
# Esegue una query SQL come superuser postgres e ne stampa il risultato grezzo.
# La connessione avviene sul socket locale del container, senza password.
# Argomenti:
#   $1  - query SQL
#   $2… - (facoltativi) altre opzioni di psql, per esempio -d <database>
# Output:
#   il risultato senza intestazioni né allineamento
#######################################
pg_query() {
    local sql="$1"; shift
    docker exec "$PG_CONTAINER" psql -U postgres "$@" -tAc "$sql"
}

#######################################
# Esegue SQL passato su stdin come superuser, fermandosi al primo errore.
# Lo stdin evita che password e comandi compaiano nella lista dei processi.
#######################################
pg_exec_stdin() {
    docker exec -i "$PG_CONTAINER" psql -U postgres -v ON_ERROR_STOP=1 -q
}

#######################################
# Genera compose e file d'ambiente di PostgreSQL, avvia il container e attende
# che sia pronto. Poi riallinea la password del superuser e crea ruoli e
# database applicativi. Ripetibile.
# Globali:
#   POSTGRES_STACK_DIR, TEMPLATES_DIR, PG_APP_ROLES, PG_SUPER_PASSWORD
#######################################
setup_postgres() {
    local dir="$POSTGRES_STACK_DIR" tpl="$TEMPLATES_DIR/postgres"
    step "PostgreSQL 17 (container $PG_CONTAINER$(is_prod && echo ', nessuna porta esposta' || echo ', porta 5432'))"
    mkdir -p "$dir"
    resolve_odoo_tuning
    render_template "$tpl/docker-compose.yml" "$dir/docker-compose.yml" PG_MAX_CONNECTIONS
    write_test_overlay "$tpl/docker-compose.test.yml" "$dir/docker-compose.yml"
    (umask 077; render_template "$tpl/postgres.env" "$dir/postgres.env" PG_SUPER_PASSWORD)
    pg_compose up -d --remove-orphans
    wait_for "PostgreSQL" pg_healthy

    # POSTGRES_PASSWORD vale solo alla creazione del volume: per un volume
    # esistente la password del superuser va impostata esplicitamente.
    pg_set_password postgres "$PG_SUPER_PASSWORD"

    local role pw_var
    for role in "${!PG_APP_ROLES[@]}"; do
        pw_var="${PG_APP_ROLES[$role]}"
        pg_ensure_role "$role" "${!pw_var}"
        pg_ensure_database "$role" "$role"
        ok "database '$role' · utente '$role'"
    done
}

#######################################
# Imposta la password di un ruolo esistente.
# Argomenti:
#   $1 - nome del ruolo
#   $2 - password (caratteri già validati da load_secrets)
#######################################
pg_set_password() {
    printf "ALTER ROLE %s PASSWORD '%s';\n" "$1" "$2" | pg_exec_stdin
}

#######################################
# Crea un ruolo con login e CREATEDB, o lo riallinea se esiste già. Ripetibile.
# Argomenti:
#   $1 - nome del ruolo (identificatore SQL semplice)
#   $2 - password (caratteri già validati da load_secrets)
#######################################
pg_ensure_role() {
    local role="$1" password="$2"
    pg_exec_stdin <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '$role') THEN
    CREATE ROLE $role LOGIN CREATEDB PASSWORD '$password';
  ELSE
    ALTER ROLE $role LOGIN CREATEDB PASSWORD '$password';
  END IF;
END \$\$;
SQL
}

#######################################
# Crea un database se non esiste. Un database già presente non viene toccato.
# Argomenti:
#   $1 - nome del database
#   $2 - ruolo proprietario
#######################################
pg_ensure_database() {
    local db="$1" owner="$2"
    if ! pg_query "SELECT 1 FROM pg_database WHERE datname='$db'" | grep -q 1; then
        docker exec "$PG_CONTAINER" psql -U postgres -v ON_ERROR_STOP=1 -q \
            -c "CREATE DATABASE $db OWNER $owner"
    fi
}
