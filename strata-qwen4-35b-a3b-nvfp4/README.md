# Strata — Qwen4-35B-A3B (GGUF) su Docker

Stack Docker per servire **Qwen4-35B-A3B** tramite **Strata LLM** su una
singola **RTX 5090**, replicando la struttura classica dei nostri altri
progetti: un `docker-compose.yml` base, un'overlay `docker-compose.proxy.yml`
(nginx + HTTPS + Let's Encrypt) e la configurazione tutta in variabili
environment (`.env`), lette dall'**entrypoint dell'immagine sottile**
(`Dockerfile` + `entrypoint.sh`) costruita sopra l'immagine ufficiale Strata:
il wrapper sincronizza solo la API key nel volume dedicato, poi delega
all'entrypoint ufficiale che mappa le variabili sui flag di `strata launch`.

## Il modello

- **Qwen4-35B-A3B** è un MoE con **35B parametri totali / 3B attivi** per
  token. Serve il file GGUF **Unsloth `UD-Q4_K_XL`** (~36 GB).
- **Perché sta in una 5090 (32 GB):** in VRAM ci stanno solo il tronco attivo
  (~3B) e un KV cache piccolo (int8), mentre l'arena degli esperti vive nella
  RAM di sistema dietro il *"looped transformer"* di Strata (`LOOP=on`).
- **DRAFTING=`auto`** abilita il draft layer **MTP** su questo modello
  (decoding speculativo). È la controparte Strata della strategia MTP che usava
  l'old SGLang stack.
- **Nota quantizzazione:** la cartella si chiama `...nvfp4` per continuità
  con l'old SGLang stack, ma Strata consuma **GGUF**, non NVFP4. I pesi
  `RadixArk/Qwen4-35B-A3B-NVFP4` (NVFP4) dell'old progetto **non sono riutiliz-
  zabili** da Strata, quindi usiamo il GGUF pubblico Unsloth (download fresco
  nel volume `strata-data`).

## Struttura

```
strata-qwen4-35b-a3b-nvfp4/
├── docker-compose.yml          # servizio Strata (base)
├── docker-compose.proxy.yml    # overlay: nginx + docker-gen + acme-companion
├── Dockerfile                  # build sottile sull'immagine ufficiale (pinned)
├── entrypoint.sh               # wrapper: sincronizza la API key, poi entrypoint ufficiale
├── .dockerignore               # tiene .env fuori dal build context
├── .env                        # valori live (NON commit) — i secret sono qui
├── .env.example                # template documentato
├── nginx/
│   └── default.conf            # conf nginx (upstream strata:8080, TLS, h2, limiti)
└── docker-gen/
    └── template.tmpl           # template no-op (upstream fisso in default.conf)
```

I volumi Docker creati:

| Volume | Contenuto |
|--------|-----------|
| `strata-qwen4-35b-a3b-nvfp4_strata-data` → `/data` | modello GGUF (~36 GB), stato Strata, cache di tune |
| `strata-qwen4-35b-a3b-nvfp4_strata-keys` → `/keys` | file API key (`api-key`) — convenzione come il vecchio `sglang-keys` |
| `nginx-certs` | certificati Let's Encrypt (creato solo con l'overlay proxy) |
| `nginx-html` | webroot (challenge ACME) |
| `acme-data` → `/etc/acme.sh` | stato di acme.sh |

L'immagine è una **build sottile** sull'ufficiale
`ghcr.io/niko1221/strata:0.2.28-cuda13` (pinned come `ARG BASE_IMAGE` nel
`Dockerfile`). La base è un artefatto di release autosufficiente — Terminal
con Python 3.12 bundled e wheel hash-locked, 5 librerie OS + `tini`, e il
pacchetto engine verificato: non esiste un livello di pacchetti da
"aggiornare", gli update arrivano come **nuovi tag** dell'immagine. La build
aggiunge solo `entrypoint.sh`, un wrapper che sincronizza la API key nel
volume `strata-keys` e poi esegue l'entrypoint ufficiale, che mappa le
variabili environment (`FAMILY`, `MODEL`, `LOOP`, ...) sui flag di
`strata launch` (variabile vuota = flag omesso = default interno di Strata).
Tutto il resto (tini, healthcheck, `/data`, `PORT=8080`) viene ereditato
dalla base.

## Prerequisiti

1. Docker + Compose + plugin **NVIDIA** sul host.
2. Una macchina raggiungibile da Internet con un nome pubblico (per HTTPS,
   es. DuckDNS) già puntato al suo IP.
3. `PORT_HOST` (default `1240`) libero sul host (solo se usi il fallback
   senza proxy; con HTTPS si usa 443).

## Setup

1. **Configura l'ambiente**

   ```bash
   cd strata-qwen4-35b-a3b-nvfp4
   cp .env.example .env
   ```

   poi edita `.env`: imposta `API_KEY` (stringa lunga), e per HTTPS
   `LETSENCRYPT_DOMAIN` / `LETSENCRYPT_EMAIL`. Il modello e i parametri
   (famiglia, quant, loop, drafting, KV) stanno già in `.env`; una
   variabile assente significa "default di Strata" (vedi tabella sotto).

2. **Avvio senza HTTPS (fallback locale)**

   ```bash
   docker compose up -d --build
   docker compose logs -f strata
   ```

   (`--build` costruisce l'immagine sottile sopra la base ufficiale: serve al
   primo avvio e ogni volta che cambi la base nel `Dockerfile`.)

   **Il primo avvio scarica il modello (~36 GB) e fa un tune una-tantum**,
   quindi richiede tempo: minuti con una linea veloce, ~40+ minuti altrimenti.
   Il container resta `starting` (non `unhealthy`) per tutta la finestra, grazie
   a `start_period: 7200s` nel healthcheck.

3. **Avvio con HTTPS (la struttura completa)**

   ```bash
   docker compose -f docker-compose.yml -f docker-compose.proxy.yml up -d --build
   ```

   Serve `https://<LETSENCRYPT_DOMAIN>/v1/*` (OpenAI-compatible), gestendo il
   challenge ACME su :80. Il certificato viene riletto al volo dal watch-loop
   nell'entrypoint di nginx.

   > Nota: con l'overlay il fallback locale resta attivo — la `1240` continua
   > a ascoltare (compose *merge* le liste `ports`, il `ports: []` dell'overlay
   > non la rimuove). L'ingresso pubblico è sempre la nginx su 443, stesso
   > comportamento degli stack classici.

## Verifica

```bash
# API (OpenAI-compatible), con la API key di .env
curl -s http://localhost:1240/v1/models -H "Authorization: Bearer $(grep '^API_KEY=' .env | cut -d= -f2)"

# oppure, con HTTPS
curl -s https://<LETSENCRYPT_DOMAIN>/v1/models -H "Authorization: Bearer $(grep '^API_KEY=' .env | cut -d= -f2)"

# test di chat
curl -s http://localhost:1240/v1/chat/completions \
  -H "Authorization: Bearer $(grep '^API_KEY=' .env | cut -d= -f2)" \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen4-35b-a3b","messages":[{"role":"user","content":"Ciao"}]}'
```

L'healthcheck ufficiale dell'immagine base fa `GET /v1/models` con la API key
e considera il container *healthy* solo quando il server risponde con un
modello caricato.

## Parametri

Tutti i parametri sono variabili environment lette dall'entrypoint nativo
dell'immagine Strata; una variabile **non definita in `.env`** non viene
passata al container e Strata applica il proprio default interno. Le principali:

| Variabile | Default | Significato |
|-----------|---------|-------------|
| `FAMILY`  | `qwen4-35b-a3b` | famiglia del modello |
| `MODEL`   | `UD-Q4_K_XL`    | quantizzazione GGUF (Unsloth) |
| `ALLOW_DOWNLOAD` | `1` | scarica il GGUF in `/data` al primo avvio |
| `LOOP`    | `on`            | looped transformer (esperti in RAM host) |
| `DRAFTING`| `auto`          | draft layer MTP su questo modello |
| `KV`      | `int8`          | dtype del KV cache (low VRAM) |
| `VISION`  | `on`            | il modello legge immagini (il file picture-reader, ~0.9 GB, viene scaricato col modello al primo avvio); `off` = solo testo; anche `gpu` / `cpu` |
| `TUNE`    | `quick`         | tune una-tantum per scheda |
| `CONTEXT` | *(vuoto)*       | finestra di contesto in token, es. `32768` |
| `PARALLEL`| `1`             | stream concorrenti; **fissa a 1** finché `LOOP=on` (vedi note operative: l'auto-fit di Strata 0.2.28 salva `parallel=4` per questa build GGUF e l'engine 0.1.76 rifiuta `--batch > 0` con il loop-adapter) |
| `MODEL_PATH` | *(vuoto)*    | usa file già presenti invece di scaricare |
| `GPU`     | *(vuoto)*       | quale GPU (ne abbiamo una) |
| `API_KEY` | *(vuoto)*       | chiave fissa (16+ char); il wrapper la specchia in `/keys/api-key`; vuota = viene riusata quella sul volume, altrimenti Strata ne genera una (salvata nello stesso file alla stop pulita) |
| `HF_TOKEN`| *(vuoto)*       | token HuggingFace: letto automaticamente dal downloader di Strata, inviato solo agli host HF (i nostri repo sono pubblici, resta ininfluente) |
| `PORT_HOST`| `1240`         | porta host (fallback senza proxy) |

Per aggiornare a una release più recente di Strata, cambia il tag in
`ARG BASE_IMAGE` nel `Dockerfile` e rifai `docker compose up -d --build`
(ritira la base nuova e ricostruisce lo strato sottile). Se il nuovo engine
invalida il tuning, avvia una volta con `RETUNE=1`.

## Note operative

- **API key:** il wrapper `entrypoint.sh`, prima di delegare all'entrypoint
  ufficiale: `API_KEY` fissata in `.env` → la specchia in `/keys/api-key`
  (umask 077); vuota e chiave già sul volume → la riutilizza (diventa LA
  chiave); vuota e volume vuoto → lascia fare a Strata, che ne genera una e
  l'entrypoint ufficiale la scarica in `STRATA_KEY_FILE` (fissato a
  `/keys/api-key`) alla stop pulita, così il boot successivo la riprende. In
  tutti i casi la chiave vive sul volume dedicato `strata-keys`
  (stabile tra i restart, indipendente dal modello — come il vecchio
  `sglang-keys`).
- **Dati di tuning:** il tuning per-card vive nel **preset**, dentro il
  volume `strata-data` (sotto `/data/state`, insieme a preset e key nei
  default ufficiali di Strata). Nessun volume dedicato: lo stack SGLang non
  aveva un equivalente (nessun tuning) e il layout di Strata mette tutto
  sotto `/data`. `RETUNE=1` forza il ri-tuning (utile dopo un cambio di
  engine).
- **`PARALLEL=1` (vincolo engine):** con `LOOP=on`, Strata 0.2.28 calcola
  l'auto-fit di `parallel` con la tabella generica VRAM (4 sulla RTX 5090)
  anche per questa build GGUF — la regola "a misura di loop" del modello si
  applica solo alle build `.strata` — e salva quel valore nel profilo
  `launch-docker` (`/data/config/strata/profiles/` nel volume `strata-data`).
  Il serve poi lo converte in `--batch 4`, che l'engine 0.1.76 rifiuta con
  il loop-adapter (`--loop-adapter does not support --batch > 0 yet`, exit 1,
  crash-loop all'avvio). Il fix è `PARALLEL=1` in `.env`: il launch lo passa
  esplicitamente e riscrive il profilo (gli override vengono sostituiti come
  insieme a ogni avvio), così il serve non emette più `--batch`. È l'unico
  valore funzionante con `LOOP=on` su questo engine; quando una release
  futura di engine/Strata supporterà batch>0 col loop-adapter, si potrà
  alzare (es. `PARALLEL=2`) e verificare.
- **Healthcheck:** `start_period: 7200s` copre il primo avvio (download +
  tune). Un restart con modello già scaricato torna healthy in pochi minuti.
- **Stop pulito:** `stop_grace_period: 2m` + `tini` → `SIGTERM` →
  `strata launch --stop` (drain del MoE prima di uscire).
- **Porte:** `1240` (host) → `8080` (container, porta interna di Strata). Con
  l'overlay proxy la `1240` continua ad ascoltare (compose merge le liste
  `ports`); l'ingresso pubblico resta comunque la nginx su 443.

## Rimozione dell'old SGLang stack

Una volta che questo stack Strata funziona, si può eliminare la cartella
`sglang-qwen4-35b-a3b-nvfp4/` (operazione che fai tu, insieme al git). I
volumi SGLang associati (`..._hf-cache-gittensor` con i pesi NVFP4 e
`..._sglang-keys`) resteranno orfani: si rimuovono solo se non servono più
`docker volume rm <nome>` — non è fatto automaticamente.

## Vincoli (da rispettare)

- **Non committare né pushare su git** — lo fai tu.
- **Non avviare né spegnere i container** — lo fai tu; spegnerli spegnerebbe
  anche l'ambiente di questa sessione.
