# GLM-5.3-Flash custom per RX 6600 — fattibilità, budget, piano

Obiettivo owner (2026-12-14): GLM-5.3-Flash adattato a questa macchina
**senza ridurre gli expert attivi per token** (top-8 resta), prunando solo
quelli inutili per i suoi domini (Linux, Go, Rust, Godot, Blender) e
quantizzando dopo. Questo file raccoglie i conti prima di qualsiasi lavoro.

## 1. Budget massimo utilizzabile (misurato su questa macchina, 2026-12-13)

| Risorsa | Totale | Usabile per il modello | Note |
|---|---|---|---|
| RAM | 32.017 MiB | **~24 GB pinnabili** comodi (~26 GB al limite) | OS+app desktop ~6 GB; ARC/pagecache ZFS si restringe sotto pressione |
| VRAM | 8.176 MiB | ~6.4 GB liberi a riposo | desktop/compositore ~1.7 GB occupati |
| SSD | 183 GB liberi | file modello fino a ~100 GB senza problemi | lettura una tantum all'avvio + paginazione ngram |
| PCIe GPU | 4.0 x16 @16.0 GT/s (~32 GB/s teorici, verificato in sysfs 2026-12-16) | upload miss cache | il link non è il collo misurato: lo è la banda VRAM (224 GB/s) |
| RAM bandwidth | ~20 GB/s assunti | traffico expert in miss | **assunzione non misurata** (classe DDR4 dual-channel) |
| CPU | Ryzen 7 5700X, 16 thread | orchestrazione + eventuale compute miss su CPU | |

## 2. Il modello di partenza

GLM-5.3-Flash (Z.ai): **320B totali / 18B attivi per token**, 42 layer MoE
con **288 routed expert + 1 condiviso** per layer, top-8, FFN width 2048,
3 layer densi, vision tower separata. Punteggi del modello intero:
Terminal-Bench 2.1 **84.3%**, DeepSWE 63.4 (scheda ufficiale).

Esiste già un prunato: **REAP50** (patrickbdevaney, 288→144 expert/layer,
top-8 invariato): GGUF più piccola disponibile = IQ3_M da **72.1 GB** —
già oltre la RAM di questa macchina.

## 3. I conti: entrare in RAM vs girare a ≥20 tok/s

Expert pinnati: la frazione expert dei ~320B è ~300B parametri (stima:
densi/embed/vision ~20B). A quantizzazioni diverse, per stare in ~24 GB
di expert pinnati serve tenere:

| Quant expert | File intero (288 exp) | Expert tenuti per ≤24 GB pinnati | Pruning |
|---|---|---|---|
| IQ3 (~3.4 bpw) | ~127 GB | ~54/288 | −81% |
| IQ2 (~2.35 bpw) | ~88 GB | ~78/288 | −73% |
| IQ1_M (~1.9 bpw) | ~71 GB | ~97/288 | −66% |

(file intero a IQ2 ≈ 88 GB + densi; i totali GGUF pubblici confermano
l'ordine: UD-IQ1_S intero 93.1 GB, REAP50 a IQ3_M 72.1 GB con metà expert.)

**Velocità (top-8 invariato, come richiesto):** gli attivi restano 18B/token
in ogni scenario. Traffico minimo per token a IQ2 ≈ 18e9 × 2.35/8 ≈ **5.3 GB**
letti da RAM/SSD; anche ipotizzando hit di cache VRAM generose, il traffico
effettivo da RAM resta ~2.5–3.5 GB/token → **tetto ~6–8 tok/s in generazione**
(stima da banda, non misura) e prefill limitato dagli upload per batch
(~20 tok/s sull'ordine dei 512 token). Sotto la soglia di usabilità agentica
interattiva (≥20 tok/s) **indipendentemente dal pruning**: il pruning
riduce il footprint, non il traffico attivo.

**Qualità attesa dal pruning:** dall'ablazione REAP su GLM-4.7-Flash
(vLLM/Red Hat): a −25% expert la qualità standard è ~98–100% recuperata ma
il reasoning cala già (GPQA recovery ~85%); a −50% recovery standard 83–85%
e **reasoning 28–37%** (GPQA). Il nostro target (−66…−81%) è oltre il campo
validato: atteso degrado severo su reasoning generale, mitigabile solo
sui domini di calibrazione scelti (è il senso del custom).

## 4. Domini da non prunare (dai repository GitHub dell'owner)

Elenco account: `gsalucci` + `skea999` (verificato via API, 2026-12-14).
Godot/Blender: nessun repo pubblico trovato (interesse dichiarato;
`~/.config/blender` presente in locale).

**Primari — gli expert per questi domini vanno tenuti per costruzione**
(calibrazione dedicata + quota protetta per dominio):

- **Linux di sistema**: shell/bash, systemd, packaging (Alpine aports,
  Void xbps, Debian), kernel/boot (cmdline.d), Wayland/niri, networking
  (wireguard, nginx, docker) — repo: feralos, feralos-aports,
  assemble-cmdline, voidlinux-xbps-cache-proxy, ipad-second-screen
- **Go**: feralos (riscrittura Go), assemble-cmdline, feralos-dbus-audit,
  feralos-dbus-nix-resolve
- **Rust**: ursine, feralos-assistant, desktop-settings (iced GUI),
  execfilter, log-notify
- **C/C++ sistemi**: questo fork llama.cpp, embedded/reverse engineering
  (h713-projector-root, kindle/ipad toolchain)
- **Python**: HoTSPyBot (OpenCV), tooling di automazione
- **Godot**: GDScript + GDExtension C++ (dichiarato dall'owner;
  corpus da documentazione/esempi ufficiali Godot)
- **Blender**: bpy API, scripting, nodi/geometria (dichiarato;
  corpus da documentazione/esempi ufficiali Blender)

**Secondari — mantenere una quota, non azzerare:**

- Web frontend/backend (Vue/TypeScript/Node, RTMP streaming, Spring Boot):
  streamplatform, budgetApp, redsen-interview
- Ragionamento generale + italiano/inglese: una fetta di calibrazione
  generale per non collassare la chat fuori dai domini primari

**Mai prunare (strutturale):** expert condiviso, layer densi, router,
embedding, vision tower/mmproj.

## 5. Come si fa (metodo REAP, adattato)

1. **Calibrazione**: corpus dai repo sopra (codice vero, non dati generici):
   campioni da 512–4096 token da Go/Rust/shell/C++/Python/GDScript/bpy +
   una fetta generale. L'ablazione vLLM mostra che **la scelta del dataset
   conta ~10× il numero di campioni**: la mira di dominio è il valore del custom.
2. **Profiling**: punteggio REAP per expert = media su token di
   `peso_router × ‖output_expert‖`, per layer (metodo in arXiv:2510.13999;
   tool upstream `tools/moe-pruning/` in llama.cpp recente — **assente nel
   nostro albero b13083**: serve patch di conteggio in `build_moe_ffn` nel fork,
   o port del tool; il tool upstream è Python, vietato dalle nostre regole
   per codice scritto da noi → implementazione in C++ nel fork o Go).
3. **Keep-list per dominio**: unione degli expert top-k per ciascun dominio
   primario (non solo classifica globale), target ~78–97 expert/layer
   a seconda della quantizzazione scelta (tabella §3), top-8 invariato.
4. **Slice**: rimuovere le righe expert da `ffn_gate/up/down_exps`,
   rimappare le righe del router `ffn_gate_inp`, patchare `expert_count`
   nei metadata GGUF. Sulle quantizzazioni i blocchi sono per-riga: sicuro.
   Punto di partenza consigliato: il REAP50 esistente come validazione del
   metodo a −50%, poi spingere oltre solo se la qualità tiene.
5. **Quantizzare dopo il pruning** (mai prima): expert a IQ2/IQ1_M,
   densi a Q4/Q6 (mai prunati né troppo compressi).
6. **Validazione prima di sostituire qualsiasi default**: perplexity su
   testo tenuto fuori, known-answers del repo (`harness/known-answers/`),
   smoke coding reali (patch Go che compila, crate Rust che compila,
   script GDScript, script bpy) contro Qwen4 IQ3 attuale.
7. **Serving**: stesse flag della MoE cache (`-cmoe -lm none
   --moe-cache-mib 3072`, ctx 65536, KV q8_0 o f16 a seconda della
   calibrazione qualità/velocità).

## 6. Verdetto

- **Fa fattibilità tecnica: sì.** Metodo e tooling esistono (REAP, REAP50
  pubblicato, moe-scalpel), il nostro build supporta già architetture
  simili e la MoE cache.
- **Fa velocità ≥20 tok/s: no** (stima dai conti §3: ~6–8 tok/s generose,
  prefill ~20 tok/s). Con top-8 intatto — vincolo dell'owner — il traffico
  per token non scende sotto i ~2.5 GB effettivi.
- **Fa qualità generalista: no** a −73% di expert (reasoning atteso molto
  degradato). Fa invece senso come **modello specialista di dominio**
  (i suoi domini primari sopravvivono per costruzione alla calibrazione),
  da usare offline o con supervisione, non come agente principale.
- La rosa operativa resta **Qwen4 / Flint** (~3B attivi; Inkling 2 Mini
  scartato dopo prova locale a 17.5 tok/s, vedi MODELLI.md):
  è la classe che su questa macchina supera i 20 tok/s con margine.

Fonti: schede HF (API `?blobs=true` per le dimensioni), ablazione REAP
vLLM/Red Hat, playbook inference-optimization, card REAP50
(patrickbdevaney), repo GitHub gsalucci/skea999. Accesso: 2026-12-13/14.
