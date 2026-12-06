#!/usr/bin/env python3
"""resolve_addons.py — risolve i moduli Odoo richiesti e le loro dipendenze ricorsive.

Usato da `stack.sh addon sync`. Non fa installazioni: crea link nella cartella
condivisa, aggiorna i file di revisione e produce requirements.txt.

Regole:
- In modules.txt ogni riga è un modulo; "modulo #git" o "#apps modulo" fissa la cartella.
- Senza hint vince git; se il modulo esiste in entrambe le cartelle viene segnalato.
- Moduli non trovati: tolti da modules.txt (backup .bak) e aggiunti a da_revisionare.txt.
- Dipendenze non trovate: il modulo resta in modules.txt e viene scritto in dipendenze_mancanti.txt.
- I link sono relativi (../repos_git/... o ../repos_apps/...), validi sia sull'host sia nel container.
"""
import argparse
import ast
import os
import pwd
import shutil
from collections import deque
from dataclasses import dataclass, field
from pathlib import Path

# Hint ammessi in modules.txt e cartella a cui corrispondono.
HINTS = {"#git": "git", "#apps": "apps"}

REVIEW_HEADER = ("# Moduli NON trovati né in repos_git né in repos_apps.\n"
                 "# Correggi (es. aggiungi #git o #apps) e rimettili in modules.txt.\n")
MISSING_HEADER = ("# Moduli caricati ma con dipendenze NON disponibili. Restano in modules.txt.\n"
                  "# Formato: cartella del modulo, modulo, dipendenza mancante.\n")


# ── Strutture dati ──────────────────────────────────────────────────────────

@dataclass
class Owner:
    """Proprietario dei file scritti dal resolver (uid e gid numerici)."""
    uid: int
    gid: int

    @classmethod
    def from_name(cls, name):
        """Crea un Owner dal nome utente di sistema."""
        pw = pwd.getpwnam(name)
        return cls(pw.pw_uid, pw.pw_gid)


@dataclass
class Indexes:
    """Moduli disponibili: core Odoo, repos_git e repos_apps, per nome."""
    core: set
    git: dict
    apps: dict


@dataclass
class Resolution:
    """Risultato della risoluzione dei moduli richiesti e delle dipendenze."""
    resolved: dict = field(default_factory=dict)    # nome -> (cartella, path)
    not_found: dict = field(default_factory=dict)   # nome (dalla lista principale) -> hint
    missing: set = field(default_factory=set)       # (cartella, modulo che richiede, dipendenza)
    py_reqs: set = field(default_factory=set)       # librerie Python richieste
    dup_notes: set = field(default_factory=set)     # moduli presenti sia in git sia in apps
    core_skipped: set = field(default_factory=set)  # moduli core, non collegati


# ── Lettura dei file ────────────────────────────────────────────────────────

def warn(msg):
    """Stampa un avviso su stdout, con il prefisso usato dagli script bash."""
    print(f"! {msg}")


def parse_list(text):
    """Analizza il testo di modules.txt (o di da_revisionare.txt).

    Ritorna una lista di tuple (riga_originale, nome|None, hint|None), una per
    riga, nello stesso ordine. Commenti e righe vuote hanno nome None, così la
    lista si può riscrivere conservandoli. L'hint è "git", "apps" o None.
    """
    out = []
    for raw in text.splitlines():
        tokens = raw.strip().split()
        if not tokens or (tokens[0].startswith("#") and tokens[0] not in HINTS):
            out.append((raw, None, None))
            continue
        hint = next((HINTS[t] for t in tokens if t in HINTS), None)
        names = [t for t in tokens if t not in HINTS and not t.startswith("#")]
        out.append((raw, names[0] if names else None, hint))
    return out


def read_names(path):
    """Ritorna l'insieme dei nomi (primo campo di ogni riga non commentata) di un file.

    Se il file non esiste ritorna un insieme vuoto.
    """
    if not path.is_file():
        return set()
    names = set()
    for line in path.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if s and not s.startswith("#"):
            names.add(s.split()[0])
    return names


def index_git(root):
    """Indicizza i moduli dei repository git: root/<repo>/<modulo>/__manifest__.py.

    Ritorna (indice, duplicati): l'indice mappa nome -> cartella del modulo;
    duplicati è una lista di (nome, primo, scartato) per i moduli presenti in
    più repository, dove vince il primo in ordine alfabetico di percorso.
    """
    idx, dups = {}, []
    if root.is_dir():
        for manifest in sorted(root.glob("*/*/__manifest__.py")):
            mod = manifest.parent
            if mod.name in idx:
                dups.append((mod.name, idx[mod.name], mod))
            else:
                idx[mod.name] = mod
    return idx, dups


def index_apps(root):
    """Indicizza i moduli estratti da apps.odoo.com: root/<modulo>/__manifest__.py.

    Ritorna un dizionario nome -> cartella del modulo.
    """
    idx = {}
    if root.is_dir():
        for manifest in sorted(root.glob("*/__manifest__.py")):
            idx.setdefault(manifest.parent.name, manifest.parent)
    return idx


def read_manifest(mod_dir):
    """Legge __manifest__.py senza eseguirlo.

    Il manifest è un dizionario letterale: viene analizzato con ast e valutato
    con literal_eval. Ritorna (dizionario, None) oppure (None, messaggio d'errore).
    """
    f = mod_dir / "__manifest__.py"
    try:
        tree = ast.parse(f.read_text(encoding="utf-8"), filename=str(f))
    except (OSError, SyntaxError, UnicodeDecodeError) as exc:
        return None, str(exc)
    for node in reversed(tree.body):
        if isinstance(node, ast.Expr) and isinstance(node.value, ast.Dict):
            try:
                return ast.literal_eval(node.value), None
            except ValueError as exc:
                return None, str(exc)
    return None, "nessun dizionario nel manifest"


def read_requirements(mod_dir):
    """Ritorna le librerie elencate nel requirements.txt del modulo, se esiste.

    Ignora commenti, righe vuote e opzioni di pip (righe che iniziano con "-").
    """
    out = []
    f = mod_dir / "requirements.txt"
    if f.is_file():
        for line in f.read_text(encoding="utf-8").splitlines():
            s = line.split("#", 1)[0].strip()
            if s and not s.startswith("-"):
                out.append(s)
    return out


# ── Scrittura dei file ──────────────────────────────────────────────────────

def write_text(path, text, owner):
    """Scrive un file in modo atomico (file temporaneo + rename) e ne imposta il proprietario."""
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text, encoding="utf-8")
    os.lchown(tmp, owner.uid, owner.gid)
    os.replace(tmp, path)


# ── Risoluzione ─────────────────────────────────────────────────────────────

def load_indexes(args):
    """Costruisce gli indici dei moduli e stampa la diagnostica sulle cartelle.

    Segnala i moduli duplicati tra repository git e le cartelle senza moduli.
    """
    core = read_names(args.core)
    git_idx, git_dups = index_git(args.git_root)
    apps_idx = index_apps(args.apps_root)
    for name, first, second in git_dups:
        warn(f"{name}: presente in due repository git ({first} e {second}), uso il primo")

    git_repos = {mod.parent.name for mod in git_idx.values()}
    print(f"  repos_git ({args.git_root}): {len(git_idx)} moduli in {len(git_repos)} repository")
    print(f"  repos_apps ({args.apps_root}): {len(apps_idx)} moduli")
    if not git_idx:
        warn(f"nessun modulo in {args.git_root}: attesi percorsi del tipo "
             f"{args.git_root}/<repo>/<modulo>/__manifest__.py")
    if not apps_idx:
        warn(f"nessun modulo in {args.apps_root}: attesi percorsi del tipo "
             f"{args.apps_root}/<modulo>/__manifest__.py")
    return Indexes(core, git_idx, apps_idx)


def locate(name, hint, idx):
    """Trova un modulo negli indici.

    Con hint "git" o "apps" cerca solo in quella cartella; senza hint cerca
    prima in git e poi in apps. Ritorna (cartella, path) oppure None.
    """
    if hint == "git":
        return ("git", idx.git[name]) if name in idx.git else None
    if hint == "apps":
        return ("apps", idx.apps[name]) if name in idx.apps else None
    if name in idx.git:
        return ("git", idx.git[name])
    if name in idx.apps:
        return ("apps", idx.apps[name])
    return None


def resolve(entries, idx):
    """Risolve i moduli richiesti e, ricorsivamente, le loro dipendenze.

    Visita in ampiezza: ogni modulo trovato aggiunge alla coda i suoi depends.
    I moduli core vengono saltati. Un modulo della lista non trovato finisce in
    not_found; una dipendenza non trovata finisce in missing, insieme al
    modulo che la richiede. Raccoglie anche le librerie Python dai manifest
    (external_dependencies.python) e dai requirements.txt dei moduli.
    """
    res = Resolution()
    # Elementi della coda: (nome, hint, modulo che lo richiede, cartella di quel modulo).
    queue = deque((name, hint, None, None) for _, name, hint in entries if name)

    while queue:
        name, hint, parent, parent_folder = queue.popleft()
        if name in idx.core:
            res.core_skipped.add(name)
            continue
        if name in res.resolved:
            continue
        found = locate(name, hint, idx)
        if found is None:
            if parent is None:
                res.not_found.setdefault(name, hint)
            else:
                res.missing.add((parent_folder, parent, name))
            continue
        folder, mod_dir = found
        if hint is None and name in idx.git and name in idx.apps:
            res.dup_notes.add(name)
        res.resolved[name] = (folder, mod_dir)

        manifest, err = read_manifest(mod_dir)
        if manifest is None:
            warn(f"{name}: manifest non leggibile ({err})")
        else:
            for dep in manifest.get("depends", []) or []:
                queue.append((dep, None, name, folder))
            ext = manifest.get("external_dependencies") or {}
            res.py_reqs.update(ext.get("python", []) or [])
        res.py_reqs.update(read_requirements(mod_dir))
    return res


# ── Applicazione del risultato ──────────────────────────────────────────────

def link_targets(resolved, git_root, apps_root):
    """Calcola il target relativo del link per ogni modulo risolto.

    Ritorna nome -> "../repos_git/<repo>/<modulo>" o "../repos_apps/<modulo>"
    (il prefisso è il nome reale della cartella radice).
    """
    targets = {}
    for name, (folder, mod_dir) in resolved.items():
        root = git_root if folder == "git" else apps_root
        rel = mod_dir.relative_to(root).as_posix()
        targets[name] = f"../{root.name}/{rel}"
    return targets


def apply_links(active, targets, owner):
    """Crea o aggiorna i link in active.

    Un link già corretto resta invariato; un link con target diverso viene
    sostituito; un file o una cartella reale con lo stesso nome non viene
    toccato. I link non più richiesti non vengono rimossi.
    Ritorna (report, stale): report raggruppa i nomi per esito
    (creati, aggiornati, invariati, saltati); stale elenca i link in active
    che non corrispondono a nessun modulo richiesto.
    """
    active.mkdir(parents=True, exist_ok=True)
    report = {"creati": [], "aggiornati": [], "invariati": [], "saltati": []}
    for name in sorted(targets):
        p, t = active / name, targets[name]
        if p.is_symlink():
            if os.readlink(p) == t:
                report["invariati"].append(name)
                continue
            p.unlink()
            kind = "aggiornati"
        elif p.exists():
            warn(f"{p} esiste ed è una cartella/file reale: lo lascio com'è")
            report["saltati"].append(name)
            continue
        else:
            kind = "creati"
        os.symlink(t, p)
        os.lchown(p, owner.uid, owner.gid)
        report[kind].append(name)
    stale = sorted(n for n in os.listdir(active)
                   if (active / n).is_symlink() and n not in targets)
    return report, stale


def prune_module_list(list_path, entries, not_found, owner):
    """Toglie da modules.txt i moduli non trovati, dopo averne fatto un backup .bak.

    Non fa nulla se tutti i moduli sono stati trovati. Commenti e righe vuote
    vengono conservati.
    """
    if not not_found:
        return
    backup = list_path.with_name(list_path.name + ".bak")
    if list_path.exists():
        shutil.copy2(list_path, backup)
        os.lchown(backup, owner.uid, owner.gid)
    kept = [raw for raw, name, _ in entries if name not in not_found]
    write_text(list_path, "\n".join(kept) + "\n", owner)


def update_review(review_path, not_found, owner):
    """Aggiunge a da_revisionare.txt i moduli non trovati che non vi sono già.

    Se il file è vuoto o non esiste lo crea con l'intestazione. Ogni riga
    conserva l'hint originale, così il modulo si può rimettere in lista così com'è.
    """
    review_text = review_path.read_text(encoding="utf-8") if review_path.exists() else ""
    if not review_text:
        review_text = REVIEW_HEADER
    existing = {n for _, n, _ in parse_list(review_text) if n}
    new_lines = []
    for name, hint in sorted(not_found.items()):
        if name in existing:
            continue
        tag = f"#{hint} " if hint else ""
        where = f"#{hint}" if hint else "git né apps"
        new_lines.append(f"{tag}{name}   # non trovato in {where}")
    if new_lines:
        review_text = review_text.rstrip("\n") + "\n" + "\n".join(new_lines) + "\n"
    write_text(review_path, review_text, owner)


def write_missing(missing_path, missing, owner):
    """Riscrive da zero dipendenze_mancanti.txt, così riflette lo stato attuale."""
    text = MISSING_HEADER + "".join(
        f"#{folder}  {mod}  manca: {dep}\n" for folder, mod, dep in sorted(missing))
    write_text(missing_path, text, owner)


def write_requirements(req_path, py_reqs, owner):
    """Scrive requirements.txt per l'immagine Odoo, una libreria per riga, ordinate."""
    write_text(req_path, "".join(f"{r}\n" for r in sorted(py_reqs)), owner)


def print_report(res, targets, report, stale, idx):
    """Stampa il riepilogo del sync."""
    n_git = sum(1 for f, _ in res.resolved.values() if f == "git")
    print("== Risultato sync moduli ==")
    print(f"  collegati: {len(targets)} (git {n_git}, apps {len(targets) - n_git})")
    for kind in ("creati", "aggiornati", "invariati", "saltati"):
        if report[kind]:
            print(f"  {kind}: {', '.join(report[kind])}")
    if res.core_skipped:
        print(f"  core Odoo (non collegati): {', '.join(sorted(res.core_skipped))}")
    for name in sorted(res.dup_notes):
        print(f"  ! duplicato {name}: presente in git e apps, caricato quello git")
    if res.not_found:
        print(f"  non trovati (spostati in da_revisionare.txt): {', '.join(sorted(res.not_found))}")
        print(f"    (cercati in {len(idx.git)} moduli git e {len(idx.apps)} moduli apps; "
              "se il modulo è in un repository non clonato, aggiungilo a repos.txt)")
    print(f"  dipendenze mancanti: {len(res.missing)} (vedi dipendenze_mancanti.txt)")
    if stale:
        print(f"  link non più in lista (lasciati): {', '.join(stale)}")
    print(f"  librerie python richieste: {len(res.py_reqs)} -> requirements.txt")


# ── Main ────────────────────────────────────────────────────────────────────

def parse_args(argv=None):
    """Legge le opzioni della riga di comando; tutti i percorsi sono obbligatori."""
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--list", required=True, type=Path, help="modules.txt (moduli richiesti)")
    ap.add_argument("--git-root", required=True, type=Path, help="cartella repos_git")
    ap.add_argument("--apps-root", required=True, type=Path, help="cartella repos_apps")
    ap.add_argument("--active", required=True, type=Path, help="cartella dei link letta da Odoo")
    ap.add_argument("--core", required=True, type=Path, help="elenco dei moduli nativi di Odoo")
    ap.add_argument("--review", required=True, type=Path, help="da_revisionare.txt")
    ap.add_argument("--missing", required=True, type=Path, help="dipendenze_mancanti.txt")
    ap.add_argument("--req-out", required=True, type=Path, help="requirements.txt da generare")
    ap.add_argument("--owner", default="odoo", help="proprietario dei file scritti (default odoo)")
    return ap.parse_args(argv)


def main(argv=None):
    """Esegue il sync completo: indici, risoluzione, link, file di stato, report."""
    args = parse_args(argv)
    owner = Owner.from_name(args.owner)

    idx = load_indexes(args)
    entries = parse_list(args.list.read_text(encoding="utf-8") if args.list.exists() else "")
    res = resolve(entries, idx)

    targets = link_targets(res.resolved, args.git_root, args.apps_root)
    report, stale = apply_links(args.active, targets, owner)

    prune_module_list(args.list, entries, res.not_found, owner)
    update_review(args.review, res.not_found, owner)
    write_missing(args.missing, res.missing, owner)
    write_requirements(args.req_out, res.py_reqs, owner)

    print_report(res, targets, report, stale, idx)


if __name__ == "__main__":
    main()
