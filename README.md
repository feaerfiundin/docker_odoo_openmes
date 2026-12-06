# docker_odoo_openmes

Ambiente di test e di produzione su una VM Debian con PostgreSQL 17, Odoo 18.0 e OpenMES, gestito da tre script bash, richiamabili da un unico punto di entrata `main.sh`:

| Script | Scopo |
|---|---|
| `main.sh` | punto di entrata unico: esegue i tre script insieme (`all`) o separatamente |
| `stack.sh` | installa e configura tutto lo stack, e gestisce i moduli Odoo |
| `git_repos.sh` | clona e aggiorna repository GitHub a profondità 1 |
| `import_apps.sh` | importa i moduli Odoo scompattati nella cartella `repos_apps` |

Gli script hanno due modalità, scelte con `STACK_MODE`: **test** (default), con credenziali semplici e porte aperte per comodità, e **prod**, con password casuali, HTTPS pubblico e servizi non esposti. Vedi [Installazione sulla VM](#installazione-sulla-vm) e [Test e produzione](#test-e-produzione).

## Installazione sulla VM

La procedura è la stessa per test e produzione: cambiano solo il file di configurazione (passo 3) e i prerequisiti di rete.

### Prerequisiti

- **Sistema**: Debian 12 o 13, appena installato, con un utente che può usare `sudo`. Docker viene installato dagli script.
- **Risorse consigliate**: almeno 4 GB di RAM (8 GB per la produzione), 2 CPU e 30 GB di disco. La build di OpenMES è la fase più pesante.
- **Rete**: accesso a Internet per scaricare pacchetti, immagini Docker e repository.
- **Solo produzione**:
  - due nomi di dominio, uno per Odoo e uno per OpenMES (per esempio `odoo.azienda.it` e `mes.azienda.it`), con un record DNS A (o AAAA) che punta all'IP pubblico della VM;
  - porte 80 e 443 raggiungibili da Internet, per ottenere i certificati e servire i siti;
  - porta 1883 raggiungibile dalla rete delle macchine, se useranno MQTT;
  - una VM dedicata: non riusare una VM di test, perché l'admin di OpenMES viene creato solo al primo avvio e manterrebbe la password di test.

### 1. Scaricare il repository

Il repository va in una cartella di root, perché gli script girano come root:

```
sudo apt-get update && sudo apt-get install -y git
sudo git clone https://github.com/feaerfiundin/docker_odoo_openmes.git /opt/stack-src
cd /opt/stack-src
```

### 2. Preparare repository, app e moduli

Tutti e tre i file sono facoltativi e si possono modificare anche dopo l'installazione.

- **`repos.txt`**: i repository git da clonare in `repos_git` (formato nella sezione [git_repos.sh](#git_repossh)). Modificalo con `sudo nano /opt/stack-src/repos.txt`.
- **App da apps.odoo.com**: scompatta ogni modulo in una cartella sulla VM, per esempio `/root/addon/<modulo>/__manifest__.py`, e indica la cartella con `-s` al passo 4.
- **`modules.txt`**: i moduli da attivare in Odoo. L'esempio del repository contiene `mio_modulo_proprietario`, che va sostituito o tolto. Si passa con `-m` al passo 4.

### 3. Configurare la modalità

**Test**: nessuna configurazione, è la modalità predefinita.

**Produzione**: crea il file di configurazione e impostaci modalità, domini ed email:

```
sudo install -D -m 600 -o root -g root /opt/stack-src/stack.conf.example /etc/stack/stack.conf
sudo nano /etc/stack/stack.conf
```

```
STACK_MODE=prod
ODOO_DOMAIN=odoo.azienda.it
OPENMES_DOMAIN=mes.azienda.it
ACME_EMAIL=it@azienda.it
```

Prima di proseguire, controlla che i domini puntino alla VM: `getent hosts odoo.azienda.it` deve restituire il suo IP pubblico. Se il DNS non è pronto, l'installazione completa ugualmente, ma i certificati arrivano solo quando il DNS è corretto.

### 4. Installare

```
sudo /opt/stack-src/main.sh all -m /opt/stack-src/modules.txt -s /root/addon
```

- Senza `-s`, o se la cartella non esiste, l'importazione delle app viene saltata.
- Con `-n` si installa solo lo stack, senza repository né app: utile per una prima prova.
- La prima esecuzione richiede parecchi minuti, soprattutto per la build di OpenMES e il download delle immagini Docker.
- Se si interrompe per un errore, correggi la causa e rilancia lo stesso comando: i passaggi già completati vengono saltati o ripetuti senza danni.

Alla fine compare un riepilogo con indirizzi e utenti. In test contiene anche le password; in produzione indica il file dove sono.

### 5. Verificare

```
sudo /opt/stack-src/main.sh check          verifica di sicurezza (in prod parte anche a fine installazione)
sudo /opt/stack-src/main.sh stack status   container attivi, stato e porte
```

Poi apri i siti:

| | Test | Produzione |
|---|---|---|
| Odoo | `http://IP-VM:8069`, utente `odoo`, password `odoo` | `https://odoo.azienda.it`, utente `odooadmin` |
| OpenMES | `http://IP-VM:8080`, utente `openmes`, password `openmes` | `https://mes.azienda.it`, utente `mesadmin` |

In produzione le password sono in `/etc/stack/secrets.env`:

```
sudo cat /etc/stack/secrets.env
```

### 6. Dopo l'installazione (produzione)

- **Salva le password**: copia il contenuto di `/etc/stack/secrets.env` in un gestore di password o in un altro luogo sicuro. Se perdi il file e la VM, perdi l'accesso.
- **MQTT in OpenMES**: in Admin → Connettività → MQTT imposta `broker_host = mosquitto`, utente `openmes` e la password `MQTT_OPENMES_PASSWORD` del file dei segreti.
- **Macchine e PLC**: si collegano a `mes.azienda.it:1883` con l'utente `macchine` e la password `MQTT_DEVICE_PASSWORD`.
- **Backup**: i dati sono nei volumi Docker. Il database si esporta con `sudo docker exec stack-postgres pg_dumpall -U postgres > backup.sql`.

### Aggiornare

```
cd /opt/stack-src && sudo git pull
sudo /opt/stack-src/main.sh all -m /opt/stack-src/modules.txt     aggiorna tutto
sudo /opt/stack-src/main.sh stack addon sync                       solo i moduli Odoo, dopo aver cambiato modules.txt
sudo /opt/stack-src/main.sh repos update -f /opt/stack-src/repos.txt   solo i repository git
```

`all` riscarica OpenMES dal branch `OPENMES_BRANCH`, riallinea le password e riavvia i container: va lanciato quando nessuno sta lavorando.

### Se qualcosa non funziona

| Problema | Cosa controllare |
|---|---|
| Lo script si ferma con `✗` | il messaggio indica la causa; correggila e rilancia lo stesso comando |
| Un sito non risponde | `sudo docker ps -a` per i container fermi, poi `sudo docker logs stack-odoo` (o `openmes-backend`, `stack-caddy`) |
| HTTPS non funziona in produzione | DNS dei domini, porte 80/443 aperte; `sudo docker logs stack-caddy` mostra le richieste a Let's Encrypt |
| Un modulo Odoo non compare | `/home/odoo/addons/da_revisionare.txt` e `dipendenze_mancanti.txt`, poi in Odoo: Impostazioni → Modalità sviluppatore → Aggiorna elenco app |
| "lo stack è installato in modalità 'test', richiesta 'prod'" | la VM è già di test: usa una VM nuova per la produzione |

## main.sh — punto di entrata unico

**Tutto insieme.** `all` installa o aggiorna lo stack, clona i repository di `repos.txt`, importa le app scompattate e collega i moduli in un solo passaggio. I repository e le app vengono aggiunti prima del sync, così il sync dei moduli avviene una volta sola, con tutti i moduli già presenti.

```
sudo ./main.sh all                                 usa repos.txt del repository e la sorgente app predefinita
sudo ./main.sh all -m modules.txt                  installa anche questa lista di moduli sulla VM
sudo ./main.sh all -f altri_repos.txt -s /percorso/app
sudo ./main.sh all -n                              solo lo stack, senza repository né app
```

| Opzione | Default | Significato |
|---|---|---|
| `-f repos.txt` | `repos.txt` nella cartella del repository | repository da clonare in `repos_git` |
| `-s SRC` | `/home/ammstanc/addon` | app scompattate da importare in `repos_apps`; se la cartella non esiste, la fase viene saltata |
| `-m modules.txt` | nessuno | copiato in `/home/odoo/addons/modules.txt` prima del sync; la lista precedente, se diversa, viene salvata come `modules.txt.AAAAMMGG-HHMMSS` |
| `-n` | | salta repository e app |

Ordine delle fasi: pacchetti e Docker, utente `odoo`, rete, PostgreSQL, repository OCA, repository di `repos.txt`, app, Odoo, lista dei moduli, sync, OpenMES, riepilogo. Il file dei repository viene controllato prima di iniziare. Un repository che non si riesce a clonare, o un'app che non si riesce a importare, produce un avviso ma non ferma l'installazione. `all` è ripetibile come `stack.sh install`.

**Script singoli.** Gli altri gruppi passano gli argomenti allo script originale, che si comporta come se fosse lanciato direttamente:

```
sudo ./main.sh stack install | addon sync | addon list | status | down    come stack.sh
sudo ./main.sh repos clone|update|install -f repos.txt [-d DIR] [-auto yes|no]   come git_repos.sh
sudo ./main.sh apps [-n] [-s SRC] [-d DST]                                come import_apps.sh
./main.sh tune [--mode prod] [--cpu N] [--ram MB] [--env|--conf]          come tune_odoo.sh
./main.sh help
```

Gli script restano utilizzabili anche direttamente, come descritto nelle sezioni seguenti.

## Test e produzione

| | test (default) | prod |
|---|---|---|
| Password | note: `odoo/odoo`, `openmes/openmes`, `postgres/postgres` | casuali (32 caratteri), generate al primo install in `/etc/stack/secrets.env` (root, 600) |
| Nomi utente admin | `odoo` (Odoo), `openmes` (OpenMES) | `odooadmin`, `mesadmin` (configurabili) |
| Accesso web | Odoo in HTTP sulla 8069; OpenMES con Caddy e certificato interno su 8080/8443 | un Caddy dello stack su 80/443 con certificati Let's Encrypt per `ODOO_DOMAIN` e `OPENMES_DOMAIN`; HTTP reindirizzato a HTTPS; HSTS |
| PostgreSQL | porta 5432 aperta | nessuna porta: solo rete Docker interna |
| MQTT | anonimo, porte 1883 e 9001 (WebSocket) | solo con utente e password (`macchine` per i dispositivi, `openmes` per OpenMES), porta 1883, nessun WebSocket |
| Master password Odoo | hash pbkdf2 in `odoo.conf` | hash pbkdf2 in `odoo.conf`, `proxy_mode` attivo |
| Processi di Odoo | un solo processo (`workers = 0`): HTTP e websocket sulla 8069 | multiprocesso: `workers` calcolato da CPU e RAM, worker gevent sulla 8072 per `/websocket` (instradato da Caddy) |
| `odoo.conf` | root, gruppo `stack-odoo-conf` (senza membri, aggiunto solo al container Odoo), 640 | come in test |
| Cookie di OpenMES | normali | `secure` (solo HTTPS) |
| Riepilogo finale | mostra le password | indica solo dove trovarle |

La procedura passo per passo è in [Installazione sulla VM](#installazione-sulla-vm). Dettagli sulla produzione:

- **Repository in una cartella di root.** Gli script girano come root (e `git_repos.sh` anche da cron): se il repository è in una cartella modificabile da un altro utente, quell'utente può ottenere i privilegi di root. In prod lo script lo segnala.
- **Password.** Al primo install vengono generate in `/etc/stack/secrets.env`; le esecuzioni successive le rileggono. Per cambiarne una si modifica il file e si rilancia l'installazione: PostgreSQL, Odoo e Mosquitto vengono riallineati. L'admin di OpenMES invece viene creato solo al primo avvio, quindi la sua password dopo si cambia dall'interfaccia. Sono ammessi solo lettere, cifre, `.`, `_` e `-`, almeno 16 caratteri, e mai i valori di test.
- **Configurazione.** `/etc/stack/stack.conf` deve appartenere a root e non essere scrivibile da altri, altrimenti gli script si rifiutano di leggerlo. Le variabili d'ambiente hanno la precedenza sul file.
- **Modalità bloccata.** La modalità viene registrata alla prima installazione (`/opt/stack/.mode`). Un `install` in test su una VM di produzione viene rifiutato, perché riaprirebbe le porte e rimetterebbe le password note. Per forzare il cambio: `STACK_FORCE_MODE=1`.
- **MQTT.** Le macchine si collegano a `OPENMES_DOMAIN:1883` con l'utente `macchine`. La connessione non è cifrata: le credenziali viaggiano in chiaro sulla rete tra macchine e VM.
- **Verifica.** `sudo ./main.sh check` (o `stack.sh check`) controlla permessi dei file con password, il gruppo di `odoo.conf` (deve essere `stack-odoo-conf`, senza membri), password di test o corte, master password di Odoo in chiaro, accesso anonimo a MQTT, porte pubblicate (in prod sono ammesse solo 80, 443 e 1883) e proprietà del repository. In prod viene eseguito anche alla fine dell'installazione.
- **Processi di Odoo e queue_job.** I parametri si calcolano dalla macchina con `tune_odoo.sh` (vedi [tune_odoo.sh](#tune_odoosh)); l'installazione usa gli stessi calcoli. In sintesi: in prod Odoo gira con i worker e un processo gevent sulla 8072 per `/websocket`, che Caddy instrada come nella configurazione nginx della documentazione di Odoo; in test `workers = 0`, perché senza proxy il websocket non arriverebbe al processo gevent. `server_wide_modules` contiene `queue_job` quando il modulo è collegato in `active` (senza, il job runner non parte e i job restano in coda); la riga si aggiorna da sola a ogni `addon sync`, `link` e `unlink`. `check` segnala la produzione senza worker e `queue_job` attivo ma non caricato all'avvio.
- **Firewall.** Le porte pubblicate da Docker scavalcano `ufw`: per questo in prod lo stack pubblica solo 80, 443 e 1883. Per l'SSH della VM resta valido il firewall del sistema o del provider.

## Struttura del repository

Gli script in radice contengono solo l'interfaccia a riga di comando. La logica è nelle librerie in `lib/`, quindi sulla VM va copiato o clonato **l'intero repository**, non solo i file `.sh`. Gli script trovano `lib/`, `templates/` e `tools/` partendo dal proprio percorso, anche se lanciati tramite un link simbolico.

```
main.sh                                  punto di entrata unico (all, stack, repos, apps, check, tune)
stack.sh, git_repos.sh, import_apps.sh   punti d'ingresso dei singoli script (opzioni, aiuto, main)
tune_odoo.sh                             parametri di Odoo e PostgreSQL calcolati dalla macchina
lib/
  common.sh            messaggi, controlli root, run_as, wait_for, render_template
  odoo_tuning.sh       lettura della macchina e calcolo di workers, limiti, connessioni
  git_repos.sh         lettura di repos.txt, clone/update, cron
  import_apps.sh       copia verificata dei moduli in repos_apps
  stack/
    config.sh          variabili di configurazione e percorsi
    system.sh          pacchetti, Docker, utente odoo, rete Docker
    postgres.sh        container PostgreSQL, ruoli e database
    odoo.sh            configurazione, immagine e avvio di Odoo
    addons.sh          repository OCA e comando addon (sync, list, link, unlink)
    openmes.sh         sorgente, configurazione e avvio di OpenMES
    secrets.sh         password e nomi utente (fissi in test, generati in prod)
    security.sh        modalità, validazione della configurazione di prod, comando check
    proxy.sh           Caddy dello stack con HTTPS pubblico (solo prod)
    control.sh         preparazione, status, down, riepilogo finale
templates/             file generati da stack.sh (compose, overlay *.test.yml solo per il test, odoo.conf, Dockerfile, .env, mosquitto, Caddyfile)
stack.conf.example     esempio di /etc/stack/stack.conf
tools/resolve_addons.py  risolutore dei moduli e delle dipendenze usato da addon sync
```

Ogni funzione ha un commento d'intestazione con scopo, argomenti, variabili globali usate e valore di ritorno.

Nei template, le variabili nella forma `${NOME}` vengono sostituite da `render_template` solo se elencate nella chiamata. Le altre restano invariate: in `templates/openmes/docker-compose.stack.yml` le risolve docker compose leggendo il file `.env`.

## Architettura

- **PostgreSQL 17** in un container condiviso (`stack-postgres`), con i database `odoo` e `openmes`. Kosha verrà aggiunto come terzo database.
- **Odoo 18.0** in un'immagine derivata (`stack-odoo:18.0`), che installa le librerie Python richieste dai moduli.
- **OpenMES** compilato dal branch `OPENMES_BRANCH` del repository indicato in `OPENMES_REPO`, con i profili `connectivity` (MQTT).
- Una cartella `addons` nella home dell'utente di sistema `odoo`, con sottocartelle `repos_git`, `repos_apps` e `active`. Odoo legge solo `active`, che contiene link simbolici ai moduli da caricare.

Credenziali in test: `odoo:odoo` (login admin Odoo, master password `odoo`), `openmes:openmes` (admin OpenMES), `postgres:postgres` (superuser). In produzione sono casuali e si trovano in `/etc/stack/secrets.env`.

L'utente di sistema `odoo` non può accedere via SSH (`DenyUsers odoo`) e non ha shell di login.

---

## stack.sh

**Scopo.** Installa e aggiorna l'intero stack in modo ripetibile: Docker, utente `odoo`, rete Docker, PostgreSQL, repository OCA, Odoo, OpenMES e la sincronizzazione dei moduli. Include un risolutore delle dipendenze: legge una lista di moduli, cerca ogni modulo nei repository git e nelle app scompattate, segue ricorsivamente le dipendenze e crea i link in `active`.

**Uso**

```
sudo ./stack.sh install                  installa / aggiorna tutto (ripetibile)
sudo ./stack.sh addon sync               risolve modules.txt e le dipendenze, collega, installa le librerie Python
sudo ./stack.sh addon list               elenca i moduli git, apps e attivi
sudo ./stack.sh addon link <repo>/<mod>  collega un modulo git senza passare dalla lista
sudo ./stack.sh addon unlink <mod>       rimuove un link
sudo ./stack.sh status                   stato dei container
sudo ./stack.sh down                     ferma tutto, dati conservati
sudo ./stack.sh check                    verifica di sicurezza dell'installazione
```

**Variabili d'ambiente** (tutte facoltative)

| Variabile | Default | Significato |
|---|---|---|
| `STACK_DIR` | `/opt/stack` | cartella di lavoro dello stack |
| `OPENMES_DIR` | `/opt/openmes` | clone del repository OpenMES |
| `OPENMES_REPO` | `https://github.com/feaerfiundin/OpenMes.git` | repository da cui compilare OpenMES (default: il fork di `Mes-Open/OpenMes`). Se cambia rispetto alla copia in `OPENMES_DIR`, la copia viene sostituita con un nuovo clone, conservando il `.env` e quindi la `APP_KEY` |
| `OPENMES_BRANCH` | `develop-it` | branch di `OPENMES_REPO` da compilare (traduzione italiana e sospensione ERP degli ordini). Se cambia rispetto alla copia in `OPENMES_DIR`, la copia viene sostituita come per `OPENMES_REPO` |
| `STACK_MODE` | `test` | `test` oppure `prod` |
| `STACK_CONF` | `/etc/stack/stack.conf` | file di configurazione (root, non scrivibile da altri) |
| `ODOO_DOMAIN`, `OPENMES_DOMAIN` | | solo prod, obbligatori: domini pubblici di Odoo e OpenMES |
| `ACME_EMAIL` | | solo prod, obbligatorio: indirizzo per gli avvisi di Let's Encrypt |
| `ODOO_ADMIN_LOGIN` | `odoo` / prod `odooadmin` | login dell'admin di Odoo |
| `OPENMES_ADMIN_USER`, `OPENMES_ADMIN_EMAIL` | `openmes` / prod `mesadmin` | admin di OpenMES, creato al primo avvio |
| `MQTT_OPENMES_USER`, `MQTT_DEVICE_USER` | `openmes`, `macchine` | solo prod: utenti MQTT |
| `SECRETS_FILE` | `/etc/stack/secrets.env` | solo prod: file delle password |
| `OPENMES_HTTP_PORT` | `8080` | solo test: porta HTTP di OpenMES |
| `OPENMES_HTTPS_PORT` | `8443` | solo test: porta HTTPS di OpenMES |
| `ODOO_VERSION` | `18.0` | versione dell'immagine Odoo, usata anche come base dell'immagine derivata |
| `ODOO_PORT` | `8069` | solo test: porta di Odoo |
| `ODOO_WORKERS`, `ODOO_MAX_CRON_THREADS`, `ODOO_LIMIT_*`, `ODOO_DB_MAXCONN`, `ODOO_DB_MAXCONN_GEVENT`, `ODOO_QUEUE_JOB_CHANNELS`, `PG_MAX_CONNECTIONS` | calcolati | processi di Odoo e connessioni a PostgreSQL: vedi [tune_odoo.sh](#tune_odoosh) |

I repository OCA clonati all'installazione sono nell'array `OCA_REPOS` in `lib/stack/config.sh` (default: `OCA/web`, `OCA/server-tools`).

**File gestiti in `/home/odoo/addons`**

- `modules.txt`: l'elenco dei moduli richiesti, uno per riga. Una riga può contenere un hint `#git` o `#apps` per indicare dove cercare il modulo.
- `da_revisionare.txt`: moduli non trovati nei repository. Lo script li sposta qui dalla lista principale.
- `dipendenze_mancanti.txt`: dipendenze non disponibili, con la cartella in cui si trova il modulo che le richiede.
- `requirements.txt`: librerie Python richieste dai moduli collegati, installate nell'immagine Odoo.
- `modules.txt.bak`: copia della lista precedente, creata solo quando lo script sposta dei moduli.

Quando un modulo viene collegato a `active`, il link è relativo (`../repos_git/<repo>/<mod>` o `../repos_apps/<mod>`), quindi funziona sia sulla VM sia dentro il container.

**Note**

- Se un file di lista arriva da Windows, lo script ignora il ritorno a capo finale.
- In caso di errore durante `install` lo script si ferma; si può rilanciare, perché salta i passaggi già completati.

---

## tune_odoo.sh

Legge le caratteristiche della macchina e calcola i parametri di processo di `odoo.conf` e `max_connections` di PostgreSQL. Da solo non modifica niente: mostra i valori. Durante l'installazione `stack.sh` e `main.sh all` usano gli stessi calcoli per i parametri non impostati in `stack.conf` o nell'ambiente.

```
./tune_odoo.sh                                 valori per questa VM, nella modalità configurata
./tune_odoo.sh --mode prod                     come sarebbero in produzione
./tune_odoo.sh --mode prod --cpu 4 --ram 16384 simula un'altra macchina
./tune_odoo.sh --mode prod --env               righe VAR=valore da copiare in /etc/stack/stack.conf
./main.sh tune …                               lo stesso, da main.sh
```

Opzioni: `--odoo-ram MB` (RAM da dedicare a Odoo invece della stima), `--pg-max-conn N` (`max_connections` fissato: `db_maxconn` si adegua), `--conf` (righe di `odoo.conf`). Non serve `sudo`, ma senza non legge `/etc/stack/stack.conf`.

**Cosa legge**: CPU (`nproc`), RAM (`/proc/meminfo`), memoria usata dagli altri container (`docker stats`, escluso Odoo) e se la VM ha memoria dinamica (driver balloon di Hyper-V, KVM o VMware).

**Regole**, dalla [documentazione di Odoo 18 sul deployment](https://www.odoo.com/documentation/18.0/administration/on_premise/deploy.html), dal codice di Odoo 18 e dal README di `queue_job`:

| Parametro | Regola |
|---|---|
| RAM per Odoo | RAM totale meno una riserva per sistema, PostgreSQL e OpenMES: la maggiore tra metà della RAM e 1 GB + memoria degli altri container × 1,5 |
| `workers` | prod: (CPU × 2) + 1 (documentazione), al massimo RAM per Odoo / 325 MB (stima della documentazione: 80% di richieste da 150 MB, 20% da 1 GB), minimo 2. Test: 0 |
| `max_cron_threads` | 1 (documentazione: i cron consumano CPU) |
| `limit_time_cpu`, `limit_time_real` | 600 e 1200 s (esempio della documentazione) |
| `limit_request` | 8192 (esempio della documentazione) |
| `limit_memory_soft`, `limit_memory_hard` | 2048 e 2560 MiB, i predefiniti di Odoo. Odoo misura la memoria **virtuale** del worker, non la RAM, quindi non dipendono dalla RAM della macchina. I valori più bassi dell'esempio della documentazione (600 MiB e 1,6 GiB) non bastano a installare la localizzazione italiana da un worker |
| `db_maxconn` | test: 64, il predefinito di Odoo (con un solo processo Odoo avvia (db_maxconn − cron) / 2 thread HTTP). Prod: 8 per worker, perché un worker serve una richiesta alla volta e Odoo stesso stima circa 2 cursori per richiesta |
| `db_maxconn_gevent` | 32: il processo gevent serve molti websocket insieme |
| `max_connections` di PostgreSQL | (worker + cron + processo principale) × `db_maxconn` + `db_maxconn_gevent` + 3 (superuser) + 15 (OpenMES), arrotondato alla decina, minimo 100. Viene applicato al container `stack-postgres`. Se `PG_MAX_CONNECTIONS` è fissato più basso, `db_maxconn` si riduce per starci (minimo 4) e lo script avvisa |
| `[queue_job] channels` | `root:N` con N = un quarto dei worker, minimo 1: la maggior parte dei worker resta agli utenti |

Su questa VM (8 CPU, circa 6 GB di RAM) in prod risultano 9 worker, `db_maxconn` 8, `db_maxconn_gevent` 32, `max_connections` 140 e `root:2`.

**Memoria dinamica.** Se la VM ha memoria dinamica, la RAM vista dal sistema cambia nel tempo e con lei il numero di worker calcolato: lo script lo segnala. In produzione conviene assegnare alla VM RAM fissa, oppure impostare `ODOO_TUNE_RAM_MB` in `stack.conf` alla RAM minima garantita. Per fissare tutti i valori: `./tune_odoo.sh --mode prod --env` e copia le righe in `stack.conf`.

## git_repos.sh

**Scopo.** Legge un file con l'elenco dei repository GitHub e li clona in una cartella, con `--depth 1 --single-branch` sul branch indicato. Se un repository è già presente, lo aggiorna. Se cambiano il branch o l'origine, lo ricrea da zero. Con `-auto yes` installa un cron settimanale per aggiornarli.

**Uso**

```
git_repos.sh clone   -f repos.txt [-d DIR]                 clona i repository mancanti
git_repos.sh update  -f repos.txt [-d DIR]                 aggiorna quelli già presenti
git_repos.sh install -f repos.txt [-d DIR] [-auto yes|no]  come clone, con cron opzionale
```

- `-d DIR`: cartella di destinazione. Default `/home/odoo/addons/repos_git`.
- `-auto yes`: crea `/etc/cron.d/git-repos-update`, che ogni domenica alle 03:00 esegue `update`. Il log è `/var/log/git_repos.log`. Con `-auto no` o senza l'opzione non viene creato nessun cron.

**Formato di repos.txt**, una riga per repository:

```
OCA/web 18.0
https://github.com/OCA/server-tools.git 18.0
# le righe con # sono ignorate
```

Ogni riga ha il repository (come `owner/repo` oppure URL) e il branch, separati da uno spazio. Un repository per riga.

**Variabili utili:** `OWNER` (utente che possiede i repository, default `odoo`), `CRON_FILE`, `LOG_FILE`, `LOCK_FILE`.

**Note**

- Lo script gira come root, ma esegue i comandi `git` come `OWNER`, per evitare problemi di proprietà.
- Un'esecuzione alla volta: un file di lock impedisce esecuzioni concorrenti.
- Se un clone fallisce, lo script lo segnala e prosegue con gli altri.

---

## import_apps.sh

**Scopo.** Importa i moduli Odoo già scompattati da una cartella sorgente (per esempio i moduli scaricati da apps.odoo.com) nella cartella `repos_apps`. Per ogni modulo copia la cartella, verifica che la copia sia identica all'originale con `diff -r`, assegna la proprietà all'utente `odoo` e solo a quel punto cancella l'originale.

**Uso**

```
sudo ./import_apps.sh                  usa i valori di default
sudo ./import_apps.sh -n               simulazione: mostra cosa farebbe, senza toccare nulla
sudo ./import_apps.sh -s SRC -d DST    cartelle personalizzate
```

- `-s SRC`: cartella sorgente. Default `/home/ammstanc/addon`.
- `-d DST`: cartella di destinazione. Default `/home/odoo/addons/repos_apps`.
- `-n`: simulazione.

**Regole**

- Viene copiata solo una cartella che contiene `__manifest__.py`, cioè un modulo Odoo.
- Se la destinazione contiene già una cartella con lo stesso nome, non viene sovrascritta: il modulo resta nella sorgente e lo script lo segnala.
- Link simbolici, file (come zip o README) e cartelle senza manifest non vengono toccati.
- Se la copia non è identica all'originale, la copia viene eliminata e l'originale resta dove si trova.
- Lo script esce con codice diverso da zero se un modulo non è stato copiato o verificato correttamente. I moduli saltati per le regole sopra non sono errori.

Dopo l'importazione, per collegare i moduli a Odoo usa `sudo ./stack.sh addon sync`.

---

## File di input

**`repos.txt`** elenca i repository GitHub da clonare con `git_repos.sh`. Esempio incluso in questo repository.

**`modules.txt`** elenca i moduli Odoo da collegare ad Active con `stack.sh addon sync`. Esempio incluso in questo repository.

Entrambi i file accettano commenti con `#` all'inizio della riga. Per i moduli, gli hint `#git` e `#apps` indicano dove cercare il modulo.

---

## Comandi utili

I comandi presuppongono il repository in `/opt/stack-src`. Quelli con `docker` richiedono `sudo`.

**Stack**

```
sudo /opt/stack-src/main.sh help                      aiuto generale
sudo /opt/stack-src/main.sh all -m /opt/stack-src/modules.txt   installa / aggiorna tutto
sudo /opt/stack-src/main.sh stack install             solo lo stack, senza repository né app
sudo /opt/stack-src/main.sh stack status              container, stato e porte
sudo /opt/stack-src/main.sh stack down                ferma tutto (i dati restano)
sudo /opt/stack-src/main.sh check                     verifica di sicurezza
/opt/stack-src/main.sh tune --mode prod               workers, limiti e connessioni calcolati per questa VM
cd /opt/stack-src && sudo git pull                    aggiorna gli script
```

**Moduli Odoo, repository e app**

```
sudo /opt/stack-src/main.sh stack addon sync                       collega i moduli di modules.txt e riavvia Odoo
sudo /opt/stack-src/main.sh stack addon list                       moduli disponibili e attivi
sudo /opt/stack-src/main.sh stack addon link web/web_responsive    collega un modulo senza passare da modules.txt
sudo /opt/stack-src/main.sh stack addon unlink web_responsive      scollega un modulo
sudo nano /home/odoo/addons/modules.txt                            modifica la lista dei moduli sulla VM
sudo cat /home/odoo/addons/da_revisionare.txt                      moduli non trovati
sudo cat /home/odoo/addons/dipendenze_mancanti.txt                 dipendenze non disponibili
sudo /opt/stack-src/main.sh repos update -f /opt/stack-src/repos.txt              aggiorna i repository git
sudo /opt/stack-src/main.sh repos install -f /opt/stack-src/repos.txt -auto yes   aggiornamento settimanale da cron
sudo /opt/stack-src/main.sh apps -n -s /root/addon                 simula l'importazione delle app
```

**Container e log**

```
sudo docker ps -a                                     tutti i container, anche quelli fermi
sudo docker logs -f stack-odoo                        log di Odoo in tempo reale (Ctrl+C per uscire)
sudo docker logs --tail 100 openmes-backend           ultime righe del log di OpenMES
sudo docker logs stack-caddy                          proxy e certificati (solo prod)
sudo docker restart stack-odoo                        riavvia un container
sudo docker stats --no-stream                         CPU e memoria per container
sudo docker system df                                 spazio occupato da immagini e volumi
sudo docker image prune                               elimina le immagini non più usate
```

Container: `stack-postgres`, `stack-odoo`, `stack-caddy` (prod), `openmes-backend`, `openmes-reverb`, `openmes-queue-worker`, `openmes-mqtt-listener`, `openmes-mosquitto`, `openmes-caddy` (test).

**PostgreSQL**

```
sudo docker exec -it stack-postgres psql -U postgres            console SQL (\l elenca i database, \q esce)
sudo docker exec -it stack-postgres psql -U postgres -d odoo    console sul database odoo
sudo docker exec stack-postgres pg_dumpall -U postgres > backup.sql            backup di tutti i database
sudo docker exec stack-postgres pg_dump -U postgres -Fc odoo > odoo.dump       backup del solo database odoo
```

Ripristino di un database (ferma prima l'applicazione che lo usa):

```
sudo docker stop stack-odoo
sudo docker exec -i stack-postgres pg_restore -U postgres -d odoo --clean --if-exists < odoo.dump
sudo docker start stack-odoo
```

**Odoo**

```
sudo docker exec -it stack-odoo odoo shell -d odoo --no-http                           shell Python di Odoo
sudo docker exec stack-odoo odoo -d odoo -u nome_modulo --stop-after-init --no-http   aggiorna un modulo
sudo docker restart stack-odoo                                                        poi riavvia Odoo
```

Backup dei file allegati di Odoo (filestore), oltre al database:

```
sudo docker run --rm -v stack-odoo_odoo-data:/data -v "$PWD":/backup alpine tar czf /backup/odoo-filestore.tgz -C /data .
```

**OpenMES**

```
sudo docker exec -it openmes-backend php artisan tinker          console di Laravel
sudo docker exec openmes-backend php artisan migrate:status      stato delle migrazioni
sudo docker exec openmes-backend php artisan queue:failed        job in coda falliti
sudo docker restart openmes-queue-worker openmes-mqtt-listener   riavvia coda e listener MQTT
```

**MQTT**

```
sudo docker exec openmes-mosquitto mosquitto_sub -h localhost -t '#' -v                          test: tutti i messaggi
sudo docker exec -it openmes-mosquitto mosquitto_sub -h localhost -t '#' -v -u openmes -P PASSWORD   prod: con utente e password
sudo docker logs --tail 50 openmes-mosquitto                                                     connessioni e accessi rifiutati
```

In prod la password passata con `-P` resta visibile nella lista dei processi finché il comando è attivo: usalo solo per prove brevi.

**Password (produzione)**

```
sudo cat /etc/stack/secrets.env                                    tutte le password
sudo grep '^ODOO_ADMIN_PASSWORD=' /etc/stack/secrets.env | cut -d= -f2   una sola password
sudo nano /etc/stack/secrets.env                                   cambia una password...
sudo /opt/stack-src/main.sh stack install                          ...e riallinea PostgreSQL, Odoo e Mosquitto
```

La password dell'admin di OpenMES si cambia invece dall'interfaccia di OpenMES, perché l'admin viene creato solo al primo avvio.

**Certificati e proxy (produzione)**

```
sudo docker exec stack-caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile   ricarica la configurazione
sudo docker logs stack-caddy 2>&1 | grep -i -E 'certificate|acme|error'                       stato dei certificati
curl -sI https://odoo.azienda.it | head -1                                                    risposta HTTPS
```
