# shellcheck shell=bash
# lib/common.sh — funzioni comuni a stack.sh, git_repos.sh e import_apps.sh.
#
# Contiene i messaggi a video, i controlli sui permessi, l'esecuzione di comandi
# come un altro utente, l'attesa di un servizio e la generazione di file da template.
# Va incluso con `source`, non eseguito direttamente.

[[ -n "${_LIB_COMMON_LOADED:-}" ]] && return 0
_LIB_COMMON_LOADED=1

# ── Messaggi ─────────────────────────────────────────────────────────────────

#######################################
# Stampa una riga di testo semplice.
# Argomenti:
#   $* - testo da stampare
# Output:
#   il testo su stdout
#######################################
log() { printf '%s\n' "$*"; }

#######################################
# Stampa l'intestazione di una fase, in ciano e preceduta da una riga vuota.
# Argomenti:
#   $* - titolo della fase
# Output:
#   l'intestazione su stdout
#######################################
step() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

#######################################
# Stampa un messaggio di esito positivo, in verde.
# Argomenti:
#   $* - testo del messaggio
# Output:
#   il messaggio su stdout
#######################################
ok() { printf '\033[1;32m✓ %s\033[0m\n' "$*"; }

#######################################
# Stampa un avviso, in giallo. Non interrompe lo script.
# Argomenti:
#   $* - testo dell'avviso
# Output:
#   l'avviso su stderr
#######################################
warn() { printf '\033[1;33m! %s\033[0m\n' "$*" >&2; }

#######################################
# Stampa un errore, in rosso, e termina lo script.
# Argomenti:
#   $* - testo dell'errore
# Output:
#   l'errore su stderr
# Esce:
#   sempre, con codice 1
#######################################
die() { printf '\033[1;31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

# ── Utenti e permessi ────────────────────────────────────────────────────────

#######################################
# Verifica se lo script gira come root.
# Ritorna:
#   0 se l'utente effettivo è root, 1 altrimenti
#######################################
is_root() { [ "$(id -u)" -eq 0 ]; }

#######################################
# Termina lo script se non gira come root.
# Argomenti:
#   $1 - (facoltativo) messaggio d'errore; default "esegui con sudo"
# Esce:
#   con codice 1 se l'utente non è root
#######################################
require_root() { is_root || die "${1:-esegui con sudo}"; }

#######################################
# Verifica se un utente di sistema esiste.
# Argomenti:
#   $1 - nome utente
# Ritorna:
#   0 se l'utente esiste, 1 altrimenti
#######################################
user_exists() { id "$1" >/dev/null 2>&1; }

#######################################
# Legge la home di un utente da /etc/passwd (o da NSS).
# Argomenti:
#   $1 - nome utente
# Output:
#   il percorso della home su stdout
#######################################
user_home() { getent passwd "$1" | cut -d: -f6; }

#######################################
# Esegue un comando come un altro utente, con HOME impostata alla sua home.
# Serve quando lo script gira come root ma i file devono appartenere all'utente.
# Argomenti:
#   $1  - utente con cui eseguire il comando
#   $2… - comando e argomenti
# Ritorna:
#   il codice di uscita del comando
#######################################
run_as() {
    local user="$1"; shift
    runuser -u "$user" -- env HOME="$(user_home "$user")" "$@"
}

# ── Attese e controlli di rete ───────────────────────────────────────────────

#######################################
# Ripete un comando ogni 2 secondi finché riesce, per al massimo 4 minuti.
# Argomenti:
#   $1  - descrizione del servizio atteso (per i messaggi)
#   $2… - comando di controllo; il suo output viene scartato
# Output:
#   un messaggio di esito quando il servizio è pronto
# Esce:
#   con codice 1 se il tempo massimo scade
#######################################
wait_for() {
    local what="$1"; shift
    local _
    for _ in $(seq 1 120); do
        if "$@" >/dev/null 2>&1; then ok "$what pronto"; return 0; fi
        sleep 2
    done
    die "timeout in attesa di: $what"
}

#######################################
# Verifica che un URL risponda con un codice HTTP di successo.
# Argomenti:
#   $1 - URL da controllare
# Ritorna:
#   0 se la risposta è 2xx o 3xx, diverso da 0 altrimenti
#######################################
http_ok() { curl -fs -o /dev/null "$1"; }

# ── Template ─────────────────────────────────────────────────────────────────

#######################################
# Genera un file da un template sostituendo solo le variabili indicate.
# Nel template una variabile si scrive ${NOME}. Le variabili non elencate
# restano invariate: serve per i file docker compose, dove ${...} va lasciato
# a docker compose.
# Argomenti:
#   $1  - percorso del template
#   $2  - percorso del file da scrivere (sovrascritto se esiste)
#   $3… - nomi delle variabili da sostituire; devono essere definite
# Esce:
#   con codice 1 se il template non esiste o una variabile non è definita
#######################################
render_template() {
    local src="$1" dst="$2" content var
    shift 2
    [ -f "$src" ] || die "template non trovato: $src"
    # Il carattere sentinella conserva gli a capo finali, che $(...) eliminerebbe.
    content="$(cat "$src"; printf x)"
    content="${content%x}"
    for var in "$@"; do
        [ -n "${!var+set}" ] || die "render_template: variabile '$var' non definita ($src)"
        content="${content//"\${$var}"/"${!var}"}"
    done
    printf '%s' "$content" > "$dst"
}
