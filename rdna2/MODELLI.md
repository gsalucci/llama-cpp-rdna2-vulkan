# Modelli candidati per RX 6600 8GB + 32GB RAM — punteggi e confronto

Raccolta del 2026-12-13 (solo benchmark pubblicati e metadati HF; nessun
download eseguito per questa indagine). Riferimenti fissi scelti dall'owner:
**Flint 40B-A2.5B** e **Qwen4-35B-A3B**. Tutti gli altri sono messi in
rapporto a questi due.

Avvertenza metodologica: le versioni di Terminal-Bench (2.0 / 2.1 / 4.1)
e gli harness (scaffold, temperatura, budget) cambiano i punteggi anche del
30–50%. I confronti hanno senso solo entro la stessa versione/fonte.
Le velocità locali stimate sono proiezioni (rapporto bande 224/360 GB/s
verso le misure pubblicate su altre GPU), non misure su questa RX 6600.

Vincoli del nostro setup (misurati, E41): VRAM libera ~6.4 GB utili,
RAM pinnabile per expert ~20–24 GB comodi (32 GB totali meno OS/desktop),
MoE cache llama.cpp (`src/llama-moe-cache.cpp`) già nel build pinnato.
Obiettivo: ≥20 tok/s in generazione + prefill rapido, qualità agentica
(tool-calling, task completion da terminale) prioritaria sulla velocità grezza.

## Scelta (owner, 2026-12-13)

I candidati finali sono due: **Qwen4-35B-A3B** e **Flint 40B-A2.5B**
(Inkling 2 Mini provato e scartato il 2026-12-16, misurato a 17.5 tok/s
in casa: sezione dedicata sotto ed EVIDENCE E43). Tutti gli altri modelli in questo documento restano
documentati per confronto ma sono fuori dalla rosa. Prossimo passo
valutato: expert pruning mirato al coding/agentico (sezione dedicata sotto).

## Ancore di riferimento

### Flint 40B-A2.5B (Recursive, ott 2026)

- 39.8B totali / 2.5B attivi, 49 layer (47 MoE, expert 2048×512×3),
  35 layer sliding-window + 14 full-attention
- Score dichiarati dal produttore: SWE-bench Pro v2 **89.7%**,
  SWE-bench Verified **74.2%**, Terminal-Bench 2.1 **54.9%**,
  LiveCodeBench v6 80.3%
- GGUF (Unsloth UD): IQ1_M 11.4 GB · Q3_K_XL 18.5 GB · **Q4_K_M 23.4 GB**
  (ggml-org) · Q4_K_XL 25.1 GB · Q5_K_XL 29.9 GB
- Ricetta pubblica collaudata (RTX 3060 12GB): expert ~20 GB in RAM pinnata,
  cache MoE 2944 MiB, ctx 131072 f16 KV, `-b/-ub 4096`:
  **58.8 tok/s decode, 1708 tok/s prefill**, needle 3/3 a 120k
- Supporto nel nostro build: sì (`src/models/flint.cpp`, b13083)
- Stima su RX 6600: ~28–36 tok/s (proiezione da banda), RAM ok, VRAM stretta
  con cache 2048–2944 MiB a ctx 65536

### Qwen4-35B-A3B (attuale)

- 35B totali / ~3B attivi, 41 blocchi (40 + MTP), ibrido Gated DeltaNet +
  sparse attention, tabella n-gram 21.7 GB separata
- Score: Terminal-Bench 2.0 **48.9%** (test indipendente appaiato, omidsaffari);
  TB 4.1: **21.2%** (Artificial Analysis, versione molto più dura);
  DeepSWE v1.1 **61.8**, NL2Repo **51.7** (scheda Qwen via omidsaffari)
- Prove d'uso agentico locale (holon.run, UD-Q4_K_XL): 22/24 task repo
  multi-turn, ~5 turni/task, 3.27× più veloce del riferimento denso
- GGUF: IQ3_XXS 15.5 GB (ISTA, **misurato qui: 30 tok/s gen, 295 tok/s prefill**)
  · IQ2_S 13.4 GB (16.3 tok/s misurato) · Q4_K_M ~32.9 GB totali
  (misurato da terzi su 3060 Ti 8GB: ~52 tok/s decode; qui atteso ~25, proiezione)
  · UD-Q4_K_XL 36.2 GB (usato da holon.run su 24GB/64GB, fuori portata RAM qui)

## Altri candidati, in rapporto alle ancore

### Inkling 2 Mini (Thinking Machines) — PROVATO E SCARTATO (2026-12-16)

- 26.4B totali / 3.4B attivi (~5.4B effettivi col looping), architettura
  looped-MoE, supporto nel nostro build (LLM_ARCH_INKLING2/LOOP)
- Score pubblicati: Terminal-Bench 2.1 **71.6%** (harness pi; Qwen3.8-27B:
  73.0 nella stessa tabella), DeepSWE v1.1 **48.2%** (vs Qwen3.8-27B 42.2);
  harness diverso da OpenCode, confronto indicativo
- GGUF: ISTA GSQ-RCO IQ3_XXS 10.6 GB; ukisai Swift IQ2_XXS 10.3 GB
- **Misurato in casa (E43): plateau ~17.5 tok/s** in ogni configurazione
  (full-offload 13.9, cache+lmnone 17.0, ub32/cache4096 17.5, ngram 17.4;
  longgen 17.8; prefill lungo 37 tok/s). Niente layer MTP
  (`--spec-type draft-mtp` non si carica). Il grafo loopato riserva
  4.5 GB di compute buffer a ubatch 512 e resta compute/dispatch-bound:
  il collo è strutturale (looping), non tuning.
- Verdetto: rimosso da catalogo, codice e disco il 2026-12-16.
  **Non riprovare su questa GPU** finché non cambia l'hardware o l'engine.

### GLM-4.7-Flash (Z.ai, gen 2026)

- 30B totali / ~3B attivi (3.6B secondo Unsloth), ctx 200k
- Score: SWE-bench Verified **59.2%** (benchlm, confronto appaiato:
  Qwen3-Coder-30B 51.6 sullo stesso benchmark); TB non trovato pubblicato
- GGUF: UD-IQ3_XXS 12.9 GB · **Q4_K_M 18.3 GB** · UD-Q4_K_XL 17.5 GB
- Fit: comodo ovunque (expert pinnati ~16 GB); velocità attesa in classe
  Qwen4 a parità di quant (proiezione). Opinioni d'uso forti per coding
  agentico, ma manca un TB pubblico per ancorarlo a Flint/Qwen4

### Qwen3.6-35B-A3B (predecessore di Qwen4)

- Stesso telaio 35B/3B, senza tabella n-gram incorporata come Qwen4 GSQ
- Score (harness Qwen): SWE-bench Verified **73.4%**, TB 2.0 **51.5%**
  → TB 2.0 sopra Qwen4 (48.9% nel test indipendente; harness diversi,
  orientativo). NL2Repo 29.4 (harness diverso da Qwen4: 51.7 non confrontabile)
- GGUF: Q4_K_M ~20.4 GB → expert pinnati ~18 GB, fit buono; velocità attesa
  in classe Qwen4 (proiezione)

### Qwen3-Coder-Next (80B-A3B, feb 2026)

- 80B totali / 3B attivi, ibrido (base Qwen3-Next-80B)
- Score: SWE-bench Verified **70.6%**, TB 2.0 **51.7%** (tabella locale unsloth)
  → qualità agentica alta, in linea con Flint/Qwen4
- GGUF: IQ3_XXS 28.5 GB · Q4_K_M 48.5 GB
- Fit: **respinto per RAM** — gli expert sono ~75B parametri: pinnarli
  richiede ~26–30 GB già a IQ3, oltre il comodo in 32 GB totali;
  in mmap+streaming la velocità crollerebbe sotto i 20 tok/s (stima)

### GLM-5.3-Flash (Z.ai) — respinto per dimensione

- **320B totali / 18B attivi**, multimodale. Score ottimi (TB 2.1 **84.3%**,
  DeepSWE 63.4) ma classe hardware diversa
- GGUF: più piccola UD-IQ1_S **93.1 GB**; anche a ~1 bit sarebbero ~40 GB
  di soli expert, oltre la RAM pinnabile; traffico attivo ~5–6 GB/token
  → poche tok/s su questo hardware (stima). Non quantizzabile qui in modo usabile

### Ling-mini-2.0 / Ring-mini-2.0 (InclusionAI)

- 16.3B totali / 1.43B attivi (1/32), contesto **32.768 max**
- GGUF presenti (anche ufficiali inclusionAI); qualità sotto la classe 30B
  e contesto dimezzato: respinti per uso agentico serio, ok come modelli
  piccoli/veloci secondari

### ERNIE-4.5-21B-A3B (Baidu)

- 21B totali / 3B attivi; GGUF Q4_K_M 14.2 GB — entra comodamente
- Segnali negativi per l'uso agentico: dataset SWE-Arena marca
  `tool_calling: false`; una valutazione terza riporta tool-calling 0/40.
  Nessun TB pubblicato trovato. Respinto finché non emergono prove contrarie

### Nemotron-3-Nano-30B-A3B (NVIDIA)

- 30B/3B, GGUF abbondanti; picco di velocità pubblicato alto
  (llamaperf: 93 tok/s gen su GPU non specificata in Q4_K_M)
- Score deboli dove conta: TB hard subset **8.5**, LiveCodeBench **12.1%**.
  Respinto per coding/agentico

### gpt-oss-20b (OpenAI)

- 21B/3.6B attivi, MXFP4 ~12 GB — fit facile
- SWE-bench Verified 60.7% (riportato da OpenAI) ma **Terminal-Bench 2.0: 3.4%**
  (mini-SWE-agent): debole proprio sul terminale autonomo. Respinto per questo uso

### Qwen3.8-27B (denso) e Qwen3-Coder-30B-A3B — respinti per profilo

- Qwen3.8-27B: TB 2.1 **73.0%** (il più alto della lista) ma denso:
  27B attivi = ~16.5 GB letti a ogni token in Q4 → su questa macchina
  pochi tok/s (nei test holon: 5–10 min/task su Apple Silicon 64 GB)
- Qwen3-Coder-30B-A3B: TB 31.3% (versione vecchia), SWE 51.6%;
  nella prova holon: veloce ma vagante (23–37 turni, timeout ~metà suite)

## Expert pruning: togliere gli expert che non servono

Idea: tenere solo gli expert più usati su un corpus di calibrazione
coding/agentico, eliminare gli altri, riducendo file, RAM pinnata e miss
della cache. È già stato fatto da altri, con tre livelli di disponibilità:

### Chi l'ha già fatto (scaricabile da HF)

- **ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-Coder**: release expert-pruned
  ufficiale del lab (512→256 expert/layer, scelti con RCO su dati code +
  agentic + vision; dichiara 91.3% dello SWE-bench Verified del modello
  intero). Dimostra che il metodo RCO di ISTA fa anche pruning, non solo
  quantizzazione mista. Modello però fuori dalla nostra rosa (Flash-Next).
- **xero0000/Qwen3.6-35B-A3B-128E-Pruned-GGUF**: 256→128 expert/layer,
  top-k 8 invariato (Qwen3.6 è il predecessore diretto di Qwen4, stesso telaio).
- **ManniX-ITA/Qwen3.6-27B-A3B-Coder-MTP-GGUF**: 256→184 expert, selezione
  mirata al codice, ~35B→27B dichiarati.
- **patrickbdevaney/GLM-5.3-Flash-REAP50-GGUF**: 288→144 expert/layer
  (dimensione/qualità comunque fuori portata RAM per noi, vedi sopra).

### Tooling esistente

- **Upstream llama.cpp**: `tools/moe-pruning/gguf_prune.py` (score REAP:
  frequenza × magnitudine d'attivazione per expert; slice dei tensori
  `ffn_*_exps` e del router, patch dei metadata). **Assente nel nostro
  albero pinnato b13083** (verificato: niente `tools/moe-pruning/`).
- **moe-scalpel** (lucafulgenzi/moe-scalpel): profiling dominio-aware +
  pruning chirurgico su GGUF (keep-list indipendenti per layer).
- Discussione ggml-org #25622: statistiche per-expert dall'imatrix usate
  per prunare OLSMoE del 25% — prova del metodo su corpus dominicale.

### Disponibilità per i nostri tre modelli (verificato 2026-12-13 via API HF)

- **Qwen4-35B-A3B**: nessun GGUF prunato serio trovato (solo varianti
  abliterate amatoriali "Pruned-Abliterated", scopo diverso: rimuovere
  filtri, non ottimizzare velocità/qualità coding)
- **Flint 40B-A2.5B**: nessuna variante pruned trovata

### Fattibilità in casa (se si decide di farlo)

1. **Profilare**: contare le selezioni expert per layer su un corpus
   coding/agentico (questo repo + harness known-answers + codice di
   esercizio) con una patch di conteggio in `build_moe_ffn` (C++ nel fork,
   dump JSON a fine run) — il nostro albero non ha le stats per-expert
   nell'imatrix, serve la patch.
2. **Slicing**: rimuovere le righe expert dai tensori `ffn_gate/up/down_exps`
   (e shared invariato), rimappare le righe del router `ffn_gate_inp`,
   aggiornare `expert_count` nei metadata. Sulle quantizzazioni i blocchi
   sono per-riga: lo slicing per righe è sicuro. Da decidere strumento:
   il tool upstream è Python (`gguf-py`), vietato dalle nostre regole per
   codice scritto da noi — un cutter in Go (stesso linguaggio del manager)
   o in C++ (tool nel fork) è la via coerente.
3. **Risultato atteso** (proiezione, da misurare): dimezzando gli expert
   (256→128) gli expert pinnati scendono da ~13.7 a ~7 GB (Qwen4 IQ3),
   il file da 15.5 a ~8.5 GB, e la frazione coperta dalla cache VRAM sale:
   atteso +20–40% di tok/s e RAM molto più libera. Rischio: qualità fuori
   dal dominio di calibrazione (chat generale, altre lingue) degrada —
   per questo ISTA calibra su code+agentic+vision insieme.

### GLM-5.3-Flash prunato: perché non entra (analisi 2026-12-14)

Fatti: 320B totali / **18B attivi per token**, 288 expert/layer in 42 layer
MoE (+3 layer densi, vision tower). Il pruning riduce i parametri *totali*,
ma **non quelli attivi per token**: il router continua a scegliere 8 expert
su quelli tenuti, e il traffico minimo per token resta
18e9 × bit-per-peso/8.

- Per stare nei ~24 GB pinnabili in 32 GB di RAM servirebbe tenere ~78/288
  expert (73% di pruning) a IQ2, o ~86 a IQ1_S: ben oltre il REAP50 già
  validato (144/288). Il GGUF REAP50 esistente (patrickbdevaney) pesa
  **72.1 GB** nella quantizzazione più piccola (IQ3_M) — da solo già
  oltre la RAM.
- Traffico/token a IQ2: ~4.5 GB letti da RAM/SSD anche con cache calda →
  tetto fisico ~4–6 tok/s (stima da banda RAM ~20 GB/s), contro i ≥20 tok/s
  richiesti (≤50 ms/token ⇒ ≤1 GB/token). Ridurre anche top-k 8→2 dimezza
  il traffico ma snatura il calcolo addestrato e resta sotto soglia.
- Conferma sperimentale pubblica: l'inference-optimization-playbook ha
  tenuto 108/288 expert con REAP (19–22/25 task vs 4–9 con selezioni
  frequency/random — la selezione REAP è decisiva), ma il build prunato
  su **4 GPU ha fatto 10.8 tok/s**: su una RX 6600 8GB sarebbe meno.
- Verdetto: prunare+quantizzare GLM-5.3-Flash lo fa *stare* su SSD
  (e in RAM a filo), ma non lo rende usabile per agenti su questo
  hardware. Resta fuori dalla rosa; i modelli della rosa hanno
  ~3B attivi, 6× meno traffico per token.

## Sintesi per il nostro hardware

1. **Flint 40B-A2.5B Q4_K_M** — miglior candidato agentico: specializzato,
   ricetta consumer-GPU già validata con MoE cache, supportato dal build,
   RAM pinnata ~20 GB fattibile, velocità attesa sopra soglia con margine.
2. **Qwen4-35B-A3B in Q4 (K_M/XL)** — aggiornamento qualità dello stesso
   modello già integrato; Q4_K_M da misurare in casa prima di sostituire
   il default IQ3 (RAM pinnata ~27 GB: stretta ma con precedenti su 8GB).
3. **GLM-4.7-Flash / Qwen3.6-35B-A3B Q4_K_M** — alternative solide e comode
   in RAM, sotto le ancore sui punteggi appaiati disponibili.
4. **Attuale Qwen4 IQ3_XXS** — storico: sostituito dai preset IQ2 in E43
   (30 tok/s misurati all'epoca, default finché non misurata migliore
   una delle sopra in velocità+qualità sui nostri task).
- **Scartato dopo prova locale: Inkling 2 Mini** — 17.5 tok/s misurati
  (compute-bound looped, niente MTP): non riprovare su questa GPU.

Fonti: schede HF (API `?blobs=true` per le dimensioni), benchlm.ai
(confronti appaiati), omidsaffari.com (Qwen4), holon.run (suite agentica
locale), datastudios/orcarouter (Qwen4 vs Qwen3.6), vdf.ai e
davidghatley.github.io (ricette consumer-GPU), schede Recursive/Thinking
Machines via MarkTechPost/Medium. Date di accesso: 2026-12-13.
