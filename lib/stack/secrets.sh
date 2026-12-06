# shellcheck shell=bash
# lib/stack/secrets.sh — password e nomi utente di tutti i componenti.
#
# In test le password sono quelle storiche e note (odoo/odoo, ecc.).
# In prod vengono generate una sola volta, casuali, e conservate in
# SECRETS_FILE (root, permessi 600): ogni esecuzione successiva le rilegge,
# quindi l'installazione resta ripetibile. Per cambiarne una basta modificarla
# nel file e rilanciare l'installazione.
#
# Le password sono limitate ai caratteri [A-Za-z0-9._-]: così si possono
# inserire senza escape in SQL, nei file .env, nel YAML e negli script Python
# passati a odoo shell. Le password generate usano solo lettere e cifre.

# Segreti gestiti: nome della variabile → valore in modalità test.
declare -A SECRET_TEST_VALUES=(
    [PG_SUPER_PASSWORD]=postgres
    [PG_ODOO_PASSWORD]=odoo
    [PG_OPENMES_PASSWORD]=openmes
    [ODOO_ADMIN_PASSWORD]=odoo
    [ODOO_MASTER_PASSWORD]=odoo
    [OPENMES_ADMIN_PASSWORD]=openmes
    [MQTT_OPENMES_PASSWORD]=openmes
    [MQTT_DEVICE_PASSWORD]=macchine
)

# Lunghezza delle password generate e minima accettata in prod.
SECRET_LENGTH=32
SECRET_MIN_LENGTH=16

#######################################
# Genera una password casuale di sole lettere e cifre.
# Usa il modulo secrets di Python, che attinge al generatore del sistema.
# Argomenti:
#   $1 - (facoltativo) lunghezza; default SECRET_LENGTH
# Output:
#   la password su stdout
#######################################
generate_secret() {
    python3 -c 'import secrets, string, sys
alphabet = string.ascii_letters + string.digits
print("".join(secrets.choice(alphabet) for _ in range(int(sys.argv[1]))))' "${1:-$SECRET_LENGTH}"
}

#######################################
# Verifica che una password sia utilizzabile: caratteri ammessi e, in prod,
# lunghezza minima e diversa dal valore di test.
# Argomenti:
#   $1 - nome della variabile (per i messaggi)
#   $2 - valore
# Esce:
#   con codice 1 se la password non è accettabile
#######################################
validate_secret() {
    local name="$1" value="$2"
    [[ "$value" =~ ^[A-Za-z0-9._-]+$ ]] \
        || die "$name: caratteri non ammessi (solo lettere, cifre, punto, trattino e trattino basso)"
    if is_prod; then
        [ "${#value}" -ge "$SECRET_MIN_LENGTH" ] \
            || die "$name: in produzione servono almeno $SECRET_MIN_LENGTH caratteri"
        [ "$value" != "${SECRET_TEST_VALUES[$name]}" ] \
            || die "$name: in produzione non si può usare la password di test"
    fi
}

#######################################
# Verifica che un nome utente sia semplice: minuscole, cifre e trattino basso,
# da 3 a 32 caratteri, iniziale alfabetica. Così è sicuro in SQL e nei file.
# Argomenti:
#   $1 - nome della variabile (per i messaggi)
#   $2 - valore
# Esce:
#   con codice 1 se il nome non è valido
#######################################
validate_username() {
    [[ "$2" =~ ^[a-z][a-z0-9_]{2,31}$ ]] \
        || die "$1: '$2' non valido (3-32 caratteri: minuscole, cifre, _; inizia con una lettera)"
}

#######################################
# Legge il valore di una variabile da SECRETS_FILE senza eseguire il file.
# Argomenti:
#   $1 - nome della variabile
# Output:
#   il valore su stdout, vuoto se non presente
#######################################
read_secret_file_value() {
    [ -f "$SECRETS_FILE" ] || return 0
    sed -n "s/^$1=//p" "$SECRETS_FILE" | tail -n1
}

#######################################
# Controlla che SECRETS_FILE appartenga a root e non sia leggibile da altri.
# Esce:
#   con codice 1 se proprietario o permessi non sono corretti
#######################################
check_secrets_file_permissions() {
    [ -f "$SECRETS_FILE" ] || return 0
    [ "$(stat -c '%u' "$SECRETS_FILE")" = 0 ] || die "$SECRETS_FILE deve appartenere a root"
    [ -z "$(find "$SECRETS_FILE" -perm /077)" ] || die "$SECRETS_FILE deve avere permessi 600 (chmod 600 $SECRETS_FILE)"
}

#######################################
# Carica tutti i segreti nelle variabili omonime e li valida.
# test: valori storici. prod: valori di SECRETS_FILE; quelli mancanti vengono
# generati e aggiunti al file, che viene creato con permessi 600 se manca.
# Valida anche i nomi utente configurati.
# Globali:
#   SECRET_TEST_VALUES, SECRETS_FILE, STACK_MODE e i nomi utente di config.sh
#######################################
load_secrets() {
    local name value
    for name in ODOO_ADMIN_LOGIN OPENMES_ADMIN_USER MQTT_OPENMES_USER MQTT_DEVICE_USER; do
        validate_username "$name" "${!name}"
    done

    if ! is_prod; then
        for name in "${!SECRET_TEST_VALUES[@]}"; do
            printf -v "$name" '%s' "${SECRET_TEST_VALUES[$name]}"
        done
        return 0
    fi

    install -d -o root -g root -m 700 "$(dirname "$SECRETS_FILE")"
    if [ ! -f "$SECRETS_FILE" ]; then
        (umask 077; printf '# Password dello stack (produzione). Generato da stack.sh: conservare in luogo sicuro.\n' > "$SECRETS_FILE")
    fi
    check_secrets_file_permissions

    local generated=0
    for name in $(printf '%s\n' "${!SECRET_TEST_VALUES[@]}" | sort); do
        value="$(read_secret_file_value "$name")"
        if [ -z "$value" ]; then
            value="$(generate_secret)"
            printf '%s=%s\n' "$name" "$value" >> "$SECRETS_FILE"
            generated=$((generated + 1))
        fi
        validate_secret "$name" "$value"
        printf -v "$name" '%s' "$value"
    done
    [ "$generated" -eq 0 ] || ok "generate $generated nuove password in $SECRETS_FILE"
}
