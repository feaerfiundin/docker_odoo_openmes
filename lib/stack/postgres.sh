# shellcheck shell=bash
# lib/stack/postgres.sh — PostgreSQL 17 condiviso (container stack-postgres).

# Ruoli applicativi: per ognuno viene creato un database con lo stesso nome,
# di cui il ruolo è proprietario. La password è uguale al nome (solo per test).
PG_APP_ROLES=(odoo openmes)

#######################################
# Esegue docker compose sul progetto di PostgreSQL.
# Argomenti:
#   $@ - sottocomando e opzioni di docker compose
#######################################
pg_compose() { docker compose -f "$POSTGRES_STACK_DIR/docker-compose.yml" "$@"; }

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
# Genera il compose di PostgreSQL, avvia il container e attende che sia pronto.
# Poi crea ruoli e database applicativi.
# Globali:
#   POSTGRES_STACK_DIR, TEMPLATES_DIR, PG_APP_ROLES
#######################################
setup_postgres() {
    step "PostgreSQL 17 (container $PG_CONTAINER, porta 5432)"
    mkdir -p "$POSTGRES_STACK_DIR"
    render_template "$TEMPLATES_DIR/postgres/docker-compose.yml" "$POSTGRES_STACK_DIR/docker-compose.yml"
    pg_compose up -d
    wait_for "PostgreSQL" pg_healthy

    local role
    for role in "${PG_APP_ROLES[@]}"; do
        pg_ensure_role "$role"
        pg_ensure_database "$role" "$role"
        ok "database '$role' · utente '$role'"
    done
}

#######################################
# Crea un ruolo con login e CREATEDB, o lo riallinea se esiste già.
# La password viene impostata uguale al nome del ruolo. Ripetibile.
# Argomenti:
#   $1 - nome del ruolo (deve essere un identificatore SQL semplice)
#######################################
pg_ensure_role() {
    local role="$1"
    docker exec -i "$PG_CONTAINER" psql -U postgres -v ON_ERROR_STOP=1 -q <<SQL
DO \$\$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '$role') THEN
    CREATE ROLE $role LOGIN CREATEDB PASSWORD '$role';
  ELSE
    ALTER ROLE $role LOGIN CREATEDB PASSWORD '$role';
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
