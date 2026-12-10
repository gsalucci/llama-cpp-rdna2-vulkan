# Thresholds (FROZEN after milestone 0 — changes need an EVIDENCE.md entry with reason, stricter only)

## Fixed constants (from MISSION.md requirements)
| quantity | value | source |
|---|---|---|
| context length | 131072 tokens | MISSION.md requirements |
| speed target | 25 tokens/s generation, PROJECTED on RX 6600 | MISSION.md requirements |
| card memory budget | 7.0 GiB of 8 GB | MISSION.md milestone 3 (desktop+driver take the rest; reasoning recorded in rdna2/memplan.md) |
| process system memory budget | 18.6 GiB (20 GB decimal) | owner directive 2026-12-09, tightening MISSION.md's 24 GiB (stricter-only; MISSION.md:157/:292 keep 24 GiB, noted in EVIDENCE.md) |
| prompt length for speed projection | 4096 tokens (report also 131072) | MISSION.md speed projection gate |
| known-answer set | harness/known-answers/prompts.tsv (14 prompts, 2 images) | frozen at milestone 0 |

## Divergence threshold (KL divergence, processor-only reference vs card run)
Status: **SET** — frozen 2026-12-10 on Medion (derivation and margin justification in rdna2/EVIDENCE.md E22). Stricter-only: a change needs an EVIDENCE entry.
Frozen threshold: 5.0e-4
Procedure (milestone 4, on Medion, IQ3_XXS), completed 2026-12-10:
1. Two processor-only llama-perplexity runs at temperature 0 over the frozen reference text
   (harness/reference-text.txt, `-c 4096`): run A saves the reference logits to /cache/m4/ref.kld,
   run B measures self-noise against A's base. The self-noise 99th percentile (p99) measured
   **0.000000** — two deterministic processor runs of the same build produce identical logits, so
   the percentile collapses to zero (that zero is itself the recorded fact: the processor path is
   deterministic). Run B's full block: Mean KLD -0.000005, 99.0% KLD 0.000000, Median KLD -0.000004.
2. Threshold = p99(self-noise) + margin = 0 + 5e-4 = **5.0e-4**. The margin is pinned at 5e-4, not
   measured here: it is the correctness gate's per-operation tolerance budget (the numerical
   deviation the project already accepts between backends), justification in rdna2/EVIDENCE.md E22.
3. The gate compares the card run's 99.0% KLD (p99) against this threshold, p99 against p99, matching
   the threshold's basis. The statistics floor (>= 100 samples) is met: 2 chunks x 2,047 KL samples.
The reference logits are computed once in a Medion box and cached in /cache/m4 (MISSION.md milestone 4);
the cache key is build identity + reference-text sha256 + n_ctx, written by harness/threshold-runs.sh.

## Other frozen numbers (set when their milestone lands, frozen on first measurement)
- Draft acceptance rate for MTP speedup: **0.7517 token-weighted** (548 accepted / 729 generated) over 14 requests (known-answer prompts + one code prompt), measured 2026-12-10 on Medion with the shipping flags + --spec-type draft-mtp, run 20261210-030447-25bd (rdna2/EVIDENCE.md E26); identical in run 5 — deterministic at temperature 0. Model-dependent, card-independent; a recorded number, not a pass gate. Stricter-only: a change needs an EVIDENCE entry.
- Cost per dispatch on RADV: cited public source, never lower than measured on Medion (milestone 6).
- Card efficiency 0.70 and DDR4-3200 51.2 GB/s theoretical: conservative inputs fixed by MISSION.md milestone 6; measured DDR4 efficiency on Medion feeds the processor term.