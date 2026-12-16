# Guida: Qwen4-35B-A3B su RX 6600 — modello, memoria, velocità, manager

Documento operativo scritto il 2026-12-13 a valle della direttiva owner
"almeno 20 tok/s, usabile" (vedi AGENTS.md). Tutti i numeri di velocità qui
sotto sono **misure su questa macchina** (RX 6600 8 GB, Ryzen 7 5700X,
32 GB RAM), non proiezioni. Le misure storiche del piano originale (RX 6600
mai misurata prima d'ora) restano in `rdna2/EVIDENCE.md` (E30/E32/E37–E42).

## TL;DR

| | prima (flag di shipping) | ora (default del manager) |
|---|---|---|
| Generazione | 5.0 tok/s | **~30 tok/s** (sessione reale lunga: 24–25) |
| Prefill (prompt lungo) | ~6–190 tok/s a seconda del caso | **229–295 tok/s** |
| Contesto | 131072 (f16) | **65536** (KV q8_0) |
| Server | — | `llama-manager start` → `http://127.0.0.1:8080/v1` |

> **Aggiornamento 2026-12-16 (E43):** il manager è diventato multi-modello
> (preset `ista-qwen4-iq2s`, `ukisai-qwen4-iq2xxs`,
> `unsloth-flint-iq2xxs`), tutti a compressione Q2. Il default ora è
> **Flint** (~34–35 tok/s misurati, ricetta adattata: cpu-share 0, cache
> 4096 MiB). Inkling 2 Mini è stato provato e rimosso (17.5 tok/s
> misurati, looped compute-bound senza MTP): non riprovare, vedi
> `rdna2/MODELLI.md`. Le sezioni seguenti descrivono in dettaglio la configurazione
> Qwen4 (ancora valida per i due preset Qwen4); punteggi e confronti tra
> modelli in `rdna2/MODELLI.md`.

## 1. Il modello

**Qwen4-35B-A3B**: 35 miliardi di parametri totali, **~3 miliardi attivi per
token** (A3B = Active 3B). È un MoE (Mixture of Experts): la massa dei
parametri dorme, ogni token ne risveglia una piccola parte.

Architettura (dagli header GGUF; piano completo in `rdna2/memplan.md`):

- 40 layer trunk + 1 layer MTP (speculative decoding), hidden size 2048
- **30 layer Gated DeltaNet** — attention lineare ricorrente: il loro stato
  è fisso (63 MiB totali), non cresce con la lunghezza del contesto
- **10 layer sparse attention** (uno ogni 4): 16 teste query, 2 teste
  KV da 256 dim., lightning indexer (top-2048 posizioni), compressione KV 4×
- **MoE**: per layer 256 expert, il router ne sceglie **8 per token**
  (+1 expert condiviso sempre attivo), expert width 512
  (matrici gate/up/down 2048×512)
- Hyper-connections a 4 stream; contesto di training 1.048.576 token
- Vocabolario ~248k token (embedding BF16 ≈ 0.55B parametri)

Conteggio: gli expert routed sono 40 × 256 × 3 × 2048 × 512 ≈ **32.2B**
parametri — quasi tutti i 35B sono expert dormienti. Per token si attivano:
8/256 degli expert (~1.0B) + condiviso (~0.13B) + parti dense (~1.5–2B)
≈ **3B attivi** ✓.

Componenti a parte (non sono parametri del modello vero e proprio):

- **Tabella n-gram** (`--ple`, 21.7 GB in Q8_0): lookup di pattern frequenti
- **Proiettore vision** mmproj BF16 (0.9 GB): path immagini
- **Testa MTP** (blocco 40, 30 tensori): draft per la speculazione

Quantizzazione: il file shard1 è 15.5 GB perché la quantizzazione RCO è
mista per-tensore a **~3.25 bit/peso** (IQ2/IQ3/Q4/Q5/Q6 a seconda del
tensore; piano completo in `tensor-allocation/` sul repo HF):
35e9 × 3.25 bit ≈ 14.2 GB + embedding BF16 + overhead ≈ 14.46 GiB di dati.
L'etichetta IQ3_XXS è la classe media della miscela.

## 2. Contesto: quanto ne hai

Configurazione attuale del manager: **65.536 token** totali (prompt +
risposta insieme; un solo slot `--parallel 1`). Il modello è addestrato
fino a 1.048.576 token, ma il limite pratico è la VRAM:

- Costo KV per token (layer di attention + indexer): 25.600 B in f16,
  **16.000 B in q8_0** (la scelta attuale: KV q8_0, indexer resta f16)
- A 65.536 token in q8_0: ~1.0 GB di VRAM. A 131.072: ~2.1 GB.

| Contesto | KV q8_0 | Generazione misurata | Note |
|---|---|---|---|
| 32.768 | ~0.5 GB | ~33 tok/s | massima velocità |
| **65.536 (default)** | ~1.0 GB | **~30 tok/s** | compromesso scelto |
| 131.072 | ~2.1 GB | 25–29 tok/s | cache expert a 2048 MiB |

Da sessione reale (contesto lungo ~14.6k token già in prompt): 23.8–25.5
tok/s — la KV che cresce sottrae VRAM alla cache expert e aggiunge letture
per token. Per cambiare: `llama-manager start --ctx 131072 --moe-cache-mib 2048`.

## 3. Mappa della memoria: SSD, RAM, VRAM

| Dove | Cosa | Quanto | Note |
|---|---|---|---|
| **SSD** | file GGUF (shard1 15.5 GB, ngram 21.7 GB, mmproj 0.9 GB) | 38 GB su disco | magazzino; letti una volta all'avvio |
| **RAM host** | expert pinnati (`-lm none`) | ~13.7 GB | copiati da SSD all'avvio, pagine bloccate (`mlock`) |
| **RAM (page cache)** | pagine della tabella n-gram | ~0.5 GB residenti | fault-in on-demand da SSD |
| **VRAM** | pesi densi 1.81 GB + cache expert 3.0 GB + KV ~1.0 GB + buffer ~0.6 GB | ~7.4–8.1 GB misurati | + ~1.7 GB del desktop |
| **VRAM (resto)** | — | — | gli expert freddi restano in RAM host |

Risposte dirette alle domande tipiche:

- **Offload su SSD?** Sì, a riposo: i file stanno su SSD. All'avvio gli
  expert vengono letti da SSD **una volta** e pinnati in RAM; da lì in poi
  i miss della cache salgono dalla RAM, non dal disco. La tabella n-gram
  invece resta mmap su SSD e pagina solo ciò che serve (~0.5 GB residenti).
- **RAM oltre la VRAM?** Sì, è il cuore della configurazione: ~14 GB di
  expert pinnati in RAM host. Senza RAM a sufficienza ripiegare su
  `-lm mmap` (pagine su disco/pagecache, upload più lenti ma misurati
  comunque sopra 20 tok/s: 23.4).
- **GTT/driver fallback**: con offload totale `-ngl 99` senza cache
  (11.6 tok/s misurati) i 15.5 GB di pesi si distribuiscono tra VRAM e
  GTT (RAM host mappata dalla GPU): tutto il traffico passa dal PCIe.

## 4. Perché è veloce: la MoE expert cache

Per token il motore deve leggere ~2.2 GB: 1.81 GB di pesi densi (sempre
attivi) + ~0.37 GB di expert scelti (8 per layer × 41 layer). Due
proprietà rendono una cache piccola sufficiente:

1. **Sparsità**: solo 8/256 expert per layer sono toccati a ogni passo;
2. **Località (Zipf)**: gli stessi expert tornano di continuo tra un token
   e l'altro. Una cache VRAM da 3072 MiB copre la quasi totalità degli
   accessi caldi.

Meccanica (implementazione in `src/llama-moe-cache.cpp`, doc in
`docs/moe-cache.md` — è il meccanismo in stile Strata già mergiato in
upstream; nessuna patch Strata esiste in locale su questa macchina):

- **Hit**: matmul expert direttamente dalla VRAM, nessun trasferimento
- **Miss**: l'expert viene uploadato dalla RAM pinnata via PCIe 4.0
  (x8, ~16 GB/s), sostituisce l'expert più freddo, poi viene calcolato
  su GPU. Con `--moe-cache-cpu-share 0` (nostro default) i miss non vengono
  mai calcolati su CPU: misurato, farlo su CPU è più lento (share 0.95 →
  16 tok/s) perché gli upload da RAM pinnata saturano già il link
- **Prefill** (batch > 32 token): la cache viene bypassata, gli expert
  necessari al batch vengono caricati a pipeline — è perché il prefill
  lungo qui misura 229–295 tok/s

Prima (flag di shipping `-ngl 42 -cmoe`): gli expert venivano *calcolati*
su CPU dagli mmap — 180 ms/token di soli expert, bound da compute del
processore (E32), totale misurato 5.0 tok/s su questa macchina.

Intorno alla cache contano anche:

- **KV q8_0**: dimezza VRAM e traffico della KV cache, liberando VRAM per
  la cache expert (+25% misurato: 11.6 → 14.6 tok/s da sola)
- **Flash attention** (`-fa 1`): +4% misurato
- **MTP** (`--spec-type draft-mtp`): la testa MTP propone token, accettazione
  misurata 0.52–0.73 (media ~2.5–2.8 token per passo verificato): +11–29%
- **Thread**: default = core fisici (8 qui). 16 thread SMT: −50% in
  generazione (misurato). Gli speculative ngram (`ngram-cache`,
  `ngram-map-k4v`) sono risultati peggiori dell'MTP su questa macchina
  (9.9–12.3 tok/s, accettazione 0.06–0.10): non usati.

Sweep completo (ogni riga una misura vera, 256 token, temp 0):
5.0 (shipping) · 5.7 (lm none) · 7.9 (ncmoe25, expert parziale CPU)
· 11.6 (full GPU) · 14.6 (+KV q8) · 15.2 (+FA) · **30.0 (+MoE cache 4096)**
· 29.2 (cache 2048) · 23.4 (cache con mmap pageable).

## 5. Configurazione finale (default del manager)

```
-m <shard1> --mmproj <mmproj> --no-mmproj-offload
-ngl 99 -cmoe -lm none --moe-cache-mib 3072
-c <ctx=65536> --parallel 1 -lv 4 --image-min-tokens 1024
-fa 1 -ctk q8_0 -ctv q8_0 --spec-type draft-mtp
--ple <ngram> --alias qwen4-35b-a3b --host 127.0.0.1 --port 8080
```

Flag per flag: `-ngl 99` tutti i layer (densi) su GPU · `-cmoe` expert in
host RAM · `-lm none` expert pinnati · `--moe-cache-mib 3072` cache VRAM
expert caldi (default regolabile via `--moe-cache-mib`) ·
`-c/--ctx` lunghezza contesto · `-fa 1` flash attention ·
`-ctk/-ctv q8_0` KV quantizzata · `--spec-type draft-mtp` speculazione MTP ·
`--ple` tabella n-gram come shard · `--no-mmproj-offload` proiettore vision
su CPU (risparmia VRAM).

Requisiti minimi: ~14 GB di RAM libera per gli expert pinnati (con meno,
`-- -lm mmap` in passthrough). VRAM: serve che restino liberi ~6.5 GB
(densi+cache+KV+buffer); il desktop qui ne occupa ~1.7 GB.

## 6. Il manager (llama-manager)

Installato solo via Nix: `nix profile install .#manager` (il wrapper
imposta `LLAMA_SERVER_BIN` alla build Vulkan wrappata del flake).

```bash
llama-manager download                  # modelli mancanti/stale, verifica SHA-256 in parallelo (bench: 3.0 GB/s aggregati su loopback)
llama-manager start                     # default: 127.0.0.1:8080, ctx 65536, cache 3072
llama-manager start --host 0.0.0.0      # espone in LAN
llama-manager start --ctx 131072 --moe-cache-mib 2048
llama-manager start -- --api-key SEKRET # arg extra a llama-server
llama-manager status                    # pid + /health + /v1/models
llama-manager stop                      # SIGTERM al solo gruppo registrato (verifica /proc), poi SIGKILL
llama-manager opencode-config           # blocco provider per opencode.json
```

Note operative:

- Directory modelli di default: `$LLAMA_MANAGER_MODELS_DIR`, poi
  `/cache/models` (box Medion), poi `~/.local/share/llama-manager/models`.
  Su questa macchina i file veri stanno in `~/models/qwen4-35b-a3b-gsq-rco/`
  e in `~/.local/share/llama-manager/models/` ci sono symlink con i nomi
  del manifest (lo shard2 del manifest è il file ngram rinominato).
- Stato (pidfile+log): `~/.local/state/llama-manager/`
  (`llama-server.log` contiene le misure per richiesta: cercare
  `print_timing`).
- Lo stop non tocca mai un `llama-server` estraneo: pidfile + verifica
  cmdline `/proc` prima del segnale. Ciclo stop/restart reale verificato
  (E42).

## 7. Stato al 2026-12-13

- Tag `llama-manager-v0.1.0` su main; CI (gate in `nixos/nix` + nix build
  completo) verde sul run precedente, nuovo run partito al push del tag.
- Server **fermo** al momento della scrittura (stop eseguito su richiesta
  durante il tag). Riavvio: `llama-manager start`.
- Evidenze complete: `rdna2/EVIDENCE.md` E37–E42. Numeri storici del piano
  originale (proiezioni RX 6600 pre-acquisto): E30/E32/E33.
