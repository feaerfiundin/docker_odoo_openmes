# shellcheck shell=bash
# lib/import_apps.sh — logica di import_apps.sh: spostamento verificato dei
# moduli Odoo scompattati da una cartella sorgente a repos_apps.
#
# Globali usate (impostate dallo script principale):
#   SRC, DST  cartella sorgente e di destinazione (percorsi assoluti)
#   OWNER     utente che possiede i moduli importati
#   DRY       1 per la simulazione, 0 per l'esecuzione reale

# Cartella sorgente predefinita, dove vengono scompattati i moduli scaricati.
IMPORT_SRC_DEFAULT="/home/ammstanc/addon"

# Codici di ritorno di import_module.
IMPORT_OK=0
IMPORT_FAILED=1
IMPORT_SKIPPED=2

#######################################
# Verifica se una cartella della sorgente si può importare.
# Non si importano: link simbolici, cartelle senza __manifest__.py (non sono
# moduli Odoo) e moduli già presenti in destinazione.
# Globali:
#   SRC, DST
# Argomenti:
#   $1 - cartella del modulo nella sorgente
#   $2 - nome del modulo
# Output:
#   il motivo dell'esclusione come avviso su stderr
# Ritorna:
#   0 se il modulo si può importare, 1 se va saltato
#######################################
can_import() {
    local dir="$1" name="$2"
    if [ -L "$dir" ]; then
        warn "$name: è un link simbolico, lo salto"
        return 1
    fi
    if [ ! -f "$dir/__manifest__.py" ]; then
        warn "$name: nessun __manifest__.py, non è un modulo Odoo: lo salto"
        return 1
    fi
    if [ -e "$DST/$name" ] || [ -L "$DST/$name" ]; then
        warn "$name: già presente in destinazione, non sovrascrivo (resta in $SRC)"
        return 1
    fi
}

#######################################
# Copia un modulo in destinazione e cancella l'originale solo se la copia è
# identica. Passi: 1. copia  2. verifica con diff -r  3. proprietà e permessi
# 4. cancellazione dell'originale. Se la copia o la verifica falliscono, la
# copia viene rimossa e l'originale resta dov'è.
# Globali:
#   SRC, DST, OWNER
# Argomenti:
#   $1 - cartella del modulo nella sorgente
#   $2 - nome del modulo
# Ritorna:
#   0 se il modulo è stato spostato, 1 altrimenti
#######################################
move_verified() {
    local dir="$1" name="$2" target="$DST/$2"
    if ! cp -a -- "$dir" "$target"; then
        warn "$name: copia fallita"
        rm -rf -- "$target"
        return 1
    fi
    if ! diff -rq -- "$dir" "$target" >/dev/null; then
        warn "$name: la copia non corrisponde all'originale, originale conservato"
        rm -rf -- "$target"
        return 1
    fi
    chown -R "$OWNER:$OWNER" "$target"
    chmod -R a+rX "$target"
    rm -rf -- "$dir"
    ok "$name: copiato e rimosso da $SRC"
}

#######################################
# Importa una cartella della sorgente, oppure la simula se DRY è 1.
# Globali:
#   DRY, DST
# Argomenti:
#   $1 - cartella nella sorgente (senza / finale)
# Ritorna:
#   IMPORT_OK, IMPORT_FAILED o IMPORT_SKIPPED
#######################################
import_module() {
    local dir="$1" name
    name="$(basename "$dir")"
    can_import "$dir" "$name" || return "$IMPORT_SKIPPED"
    if [ "$DRY" -eq 1 ]; then
        ok "[simulazione] $name → $DST/$name"
        return "$IMPORT_OK"
    fi
    move_verified "$dir" "$name" || return "$IMPORT_FAILED"
}

#######################################
# Importa tutte le cartelle di primo livello della sorgente e stampa il
# riepilogo. I file (zip, README, ecc.) vengono ignorati.
# Globali:
#   SRC, DST, OWNER, DRY
# Output:
#   l'esito di ogni modulo e un totale finale
# Ritorna:
#   0 se nessun modulo è fallito, 1 altrimenti (i moduli saltati non sono errori)
#######################################
import_all() {
    if [ "$DRY" -eq 0 ]; then
        install -d -o "$OWNER" -g "$OWNER" -m 755 "$DST"
    fi

    log "Sorgente: $SRC"
    log "Destinazione: $DST$([ "$DRY" -eq 1 ] && echo '  (simulazione)')"
    log ""

    local copied=0 skipped=0 failed=0 dir rc restore_glob
    # nullglob solo per questo ciclo: una sorgente vuota non deve produrre "SRC/*/".
    restore_glob="$(shopt -p nullglob || true)"
    shopt -s nullglob
    for dir in "$SRC"/*/; do
        rc=0
        import_module "${dir%/}" || rc=$?
        case "$rc" in
            "$IMPORT_OK")      copied=$((copied + 1)) ;;
            "$IMPORT_SKIPPED") skipped=$((skipped + 1)) ;;
            *)                 failed=$((failed + 1)) ;;
        esac
    done
    eval "$restore_glob"

    log ""
    log "Copiati: $copied · saltati: $skipped · errori: $failed"
    if [ "$DRY" -eq 0 ] && [ "$copied" -gt 0 ]; then
        log "Per attivarli in Odoo: sudo ./stack.sh addon sync  (oppure modules.txt + sync)"
    fi
    [ "$failed" -eq 0 ]
}
