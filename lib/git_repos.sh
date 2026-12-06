# shellcheck shell=bash
# lib/git_repos.sh — logica di git_repos.sh: lettura di repos.txt, clone e
# aggiornamento dei repository a profondità 1, cron settimanale.
#
# Globali usate (impostate dallo script principale):
#   OWNER      utente che possiede i repository
#   SELF       percorso assoluto di git_repos.sh, usato nel cron
#   CRON_FILE, LOG_FILE  file del cron e relativo log

#######################################
# Esegue git come OWNER quando lo script gira come root e l'utente esiste,
# altrimenti come l'utente corrente. Così i file dei repository appartengono
# a OWNER.
# Globali:
#   OWNER
# Argomenti:
#   $@ - argomenti di git
# Ritorna:
#   il codice di uscita di git
#######################################
run_git() {
    if is_root && user_exists "$OWNER"; then
        run_as "$OWNER" git "$@"
    else
        git "$@"
    fi
}

#######################################
# Converte un riferimento a repository in URL clonabile.
# "owner/repo" diventa https://github.com/owner/repo.git; un URL (://, git@)
# o un percorso assoluto resta com'è.
# Argomenti:
#   $1 - riferimento al repository
# Output:
#   l'URL su stdout
# Ritorna:
#   1 se il riferimento non è né owner/repo né un URL
#######################################
repo_url() {
    local ref="$1"
    if [[ "$ref" == *://* || "$ref" == git@* || "$ref" == /* ]]; then
        printf '%s\n' "$ref"
    elif [[ "$ref" == */* ]]; then
        printf '%s\n' "https://github.com/${ref%.git}.git"
    else
        return 1
    fi
}

#######################################
# Legge repos.txt e stampa una riga "nome<TAB>url<TAB>branch" per repository.
# Ignora righe vuote, commenti (# ovunque nella riga) e il ritorno a capo
# Windows. Il nome è l'ultima parte dell'URL senza .git.
# Argomenti:
#   $1 - percorso di repos.txt
# Output:
#   le righe normalizzate su stdout
# Esce:
#   con codice 1 se una riga non ha il branch, ha un riferimento non valido
#   o ripete un repository già in lista
#######################################
parse_list() {
    local file="$1" line ref branch url name lineno=0
    declare -A seen=()
    while IFS= read -r line || [ -n "$line" ]; do
        lineno=$((lineno + 1))
        line="${line%$'\r'}"
        line="${line%%#*}"
        read -r ref branch _ <<< "$line" || true
        [ -n "${ref:-}" ] || continue
        [ -n "${branch:-}" ] || die "$file:$lineno: manca il branch (formato: owner/repo branch)"
        url="$(repo_url "$ref")" || die "$file:$lineno: '$ref' non è né owner/repo né un URL"
        name="$(basename "${url%.git}")"
        [ -z "${seen[$name]:-}" ] || die "$file:$lineno: il repository '$name' è già in lista"
        seen[$name]=1
        printf '%s\t%s\t%s\n' "$name" "$url" "$branch"
    done < "$file"
}

#######################################
# Clona un repository a profondità 1, solo il branch richiesto.
# Crea la cartella padre (di proprietà di OWNER se possibile).
# Argomenti:
#   $1 - nome del repository (per i messaggi)
#   $2 - URL
#   $3 - branch
#   $4 - cartella di destinazione
# Ritorna:
#   0 se il clone riesce, 1 altrimenti
#######################################
clone_repo() {
    local name="$1" url="$2" branch="$3" dst="$4"
    install -d -o "$OWNER" -g "$OWNER" -m 755 "$(dirname "$dst")" 2>/dev/null || mkdir -p "$(dirname "$dst")"
    if ! run_git clone --depth 1 --single-branch --branch "$branch" --quiet -- "$url" "$dst"; then
        warn "$name: clone fallito (controlla URL e branch '$branch')"
        return 1
    fi
    ok "$name: clonato ($branch)"
}

#######################################
# Porta un repository già clonato all'ultimo commit del branch remoto:
# fetch a profondità 1, reset --hard e clean. Le modifiche locali vengono
# scartate e segnalate.
# Argomenti:
#   $1 - nome del repository (per i messaggi)
#   $2 - branch
#   $3 - cartella del repository
# Ritorna:
#   0 se l'aggiornamento riesce, 1 altrimenti
#######################################
update_repo() {
    local name="$1" branch="$2" dst="$3" before after dirty
    before="$(run_git -C "$dst" rev-parse --short HEAD)" || return 1
    dirty="$(run_git -C "$dst" status --porcelain)" || return 1
    run_git -C "$dst" fetch --depth 1 --quiet origin "$branch" || { warn "$name: fetch fallito"; return 1; }
    run_git -C "$dst" reset --hard --quiet FETCH_HEAD || return 1
    run_git -C "$dst" clean -ffdq || return 1
    after="$(run_git -C "$dst" rev-parse --short HEAD)" || return 1
    if [ -n "$dirty" ]; then
        warn "$name: scartate modifiche locali ($(printf '%s\n' "$dirty" | wc -l) voci): usa un modulo custom per le modifiche"
    fi
    if [ "$before" = "$after" ]; then
        ok "$name: già aggiornato ($branch @ $after)"
    else
        ok "$name: aggiornato ($branch $before → $after)"
    fi
}

#######################################
# Verifica se un clone esistente punta ancora al branch e all'origine attesi.
# Argomenti:
#   $1 - cartella del repository
#   $2 - URL atteso
#   $3 - branch atteso
# Output:
#   il branch attuale su stdout (serve per i messaggi)
# Ritorna:
#   0 se branch e origine coincidono, 1 se sono cambiati, 2 se git fallisce
#######################################
repo_matches() {
    local dst="$1" url="$2" branch="$3" cur origin
    cur="$(run_git -C "$dst" rev-parse --abbrev-ref HEAD)" || return 2
    origin="$(run_git -C "$dst" config --get remote.origin.url || true)"
    printf '%s\n' "$cur"
    [ "$cur" = "$branch" ] && [ "$origin" = "$url" ]
}

#######################################
# Sincronizza un singolo repository secondo la modalità richiesta.
#   clone:  clona se manca; se c'è già non fa nulla
#   update: aggiorna se c'è; se manca è un errore
# In entrambe le modalità, se branch o origine sono cambiati il clone viene
# cancellato e rifatto. Una cartella esistente che non è un repository git
# non viene mai toccata.
# Nota: la funzione viene chiamata in un contesto "cmd || ...", dove set -e è
# disattivato, quindi ogni comando controlla esplicitamente il proprio errore.
# Argomenti:
#   $1 - modalità: clone | update
#   $2 - nome del repository
#   $3 - URL
#   $4 - branch
#   $5 - cartella di destinazione
# Ritorna:
#   0 se l'operazione riesce, 1 altrimenti
#######################################
sync_one() {
    local mode="$1" name="$2" url="$3" branch="$4" dst="$5"

    if [ -e "$dst" ] && [ ! -d "$dst/.git" ]; then
        warn "$name: $dst esiste ma non è un repository git, lo lascio com'è"
        return 1
    fi

    if [ -d "$dst/.git" ]; then
        local cur rc=0
        cur="$(repo_matches "$dst" "$url" "$branch")" || rc=$?
        case "$rc" in
            0)
                if [ "$mode" = clone ]; then
                    ok "$name: già presente ($branch), salto. Usa 'update' per aggiornarlo"
                    return 0
                fi
                update_repo "$name" "$branch" "$dst"
                return
                ;;
            1)
                warn "$name: branch o origine cambiati ($cur → $branch), rifaccio il clone"
                rm -rf "$dst" || { warn "$name: impossibile rimuovere $dst"; return 1; }
                ;;
            *) return 1 ;;
        esac
    elif [ "$mode" = update ]; then
        warn "$name: non presente in $dst, uso 'clone' per scaricarlo"
        return 1
    fi

    clone_repo "$name" "$url" "$branch" "$dst"
}

#######################################
# `clone` e `update`: applica sync_one a tutti i repository di repos.txt.
# La lista viene letta e validata per intero prima di toccare qualsiasi
# repository: un errore nella lista termina lo script. Un errore su un singolo
# repository invece viene contato e si prosegue con gli altri.
# Argomenti:
#   $1 - modalità: clone | update
#   $2 - percorso di repos.txt
#   $3 - cartella di destinazione
# Output:
#   l'esito di ogni repository e un totale finale
# Ritorna:
#   0 se tutti i repository sono stati sincronizzati, 1 altrimenti
#######################################
run_list() {
    local mode="$1" file="$2" dest="$3"
    [ -f "$file" ] || die "file non trovato: $file"
    install -d -m 755 "$dest" 2>/dev/null || mkdir -p "$dest"
    if is_root && user_exists "$OWNER"; then
        chown "$OWNER:$OWNER" "$dest"
    fi

    local rows failed=0 total=0 name url branch
    # Uscita esplicita: set -e non basta se run_list è chiamata in un contesto "cmd || ...".
    rows="$(parse_list "$file")" || exit 1
    while IFS=$'\t' read -r name url branch; do
        [ -n "$name" ] || continue
        total=$((total + 1))
        sync_one "$mode" "$name" "$url" "$branch" "$dest/$name" || failed=$((failed + 1))
    done <<< "$rows"

    log ""
    log "Totale: $total · errori: $failed · cartella: $dest"
    [ "$failed" -eq 0 ] || return 1
}

#######################################
# `install -auto yes`: scrive il cron settimanale (domenica alle 03:00) che
# esegue `update` con lo stesso file e la stessa cartella. Avvisa se lo
# script è modificabile da utenti non root, perché il cron gira come root.
# Globali:
#   SELF, OWNER, CRON_FILE, LOG_FILE
# Argomenti:
#   $1 - percorso di repos.txt
#   $2 - cartella di destinazione
#######################################
install_cron() {
    local file="$1" dest="$2"
    [ -f "$file" ] || die "file non trovato: $file"
    local cmd="$SELF update -f $(realpath "$file") -d $dest"
    # Il cron gira come root: chi può modificare lo script ottiene root.
    if [ "$(stat -c '%u' "$SELF")" != 0 ] || [ "$(stat -c '%u' "$(dirname "$SELF")")" != 0 ] \
        || [ -n "$(find "$SELF" "$(dirname "$SELF")" -maxdepth 0 -perm /022)" ]; then
        warn "il cron eseguirà come root $SELF, che è modificabile da utenti non root: sposta il repository in una cartella di root (es. /opt/stack-src)"
    fi
    mkdir -p "$(dirname "$CRON_FILE")"
    cat > "$CRON_FILE" <<EOF
# git_repos: aggiornamento settimanale dei repository (domenica 03:00). Generato da git_repos.sh
SHELL=/bin/bash
PATH=/usr/local/bin:/usr/bin:/bin
0 3 * * 0 root OWNER=$OWNER $cmd >> $LOG_FILE 2>&1
EOF
    chmod 644 "$CRON_FILE"
    touch "$LOG_FILE" && chmod 644 "$LOG_FILE"
    ok "cron installato: $CRON_FILE (log: $LOG_FILE)"
}

#######################################
# `install -auto no`: rimuove il cron, se presente (modalità manuale).
# Globali:
#   CRON_FILE
#######################################
remove_cron() {
    if [ -f "$CRON_FILE" ]; then
        rm -f "$CRON_FILE"
        ok "cron rimosso: $CRON_FILE (modalità manuale)"
    else
        ok "modalità manuale: nessun cron installato"
    fi
}

#######################################
# `install`: installa o rimuove il cron settimanale. Richiede root.
# Argomenti:
#   $1 - yes | no
#   $2 - percorso di repos.txt
#   $3 - cartella di destinazione
#######################################
run_install() {
    local auto="$1" file="$2" dest="$3"
    require_root "install richiede root (scrive in $CRON_FILE)"
    if [ "$auto" = yes ]; then
        install_cron "$file" "$dest"
    else
        remove_cron
    fi
}

#######################################
# Prende un lock esclusivo sul file indicato, per impedire esecuzioni
# concorrenti (per esempio cron e uso manuale). Se la cartella del lock non è
# scrivibile usa /tmp. Il lock resta attivo fino all'uscita dello script.
# Argomenti:
#   $1 - percorso del file di lock
# Esce:
#   con codice 1 se un'altra esecuzione ha già il lock
#######################################
acquire_lock() {
    local lock="$1"
    [ -w "$(dirname "$lock")" ] || lock="/tmp/$(basename "$lock")"
    exec 9>"$lock"
    flock -n 9 || die "un'altra esecuzione è in corso"
}
