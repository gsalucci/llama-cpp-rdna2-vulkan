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
Status: **NOT YET SET** — gates that use it must fail until it is set.
Procedure (milestone 4, on Medion, IQ3_XXS):
1. Run the same build twice on the processor backend at temperature 0 over the fixed reference text;
   compute KL divergence of the two output distributions → self-noise median and 99th percentile.
2. Threshold = p99(self-noise) + margin. Margin justification recorded in rdna2/EVIDENCE.md.
3. Write the final number here, add an EVIDENCE.md entry, freeze.
The reference logits are computed once in a Medion box and cached in /cache (MISSION.md milestone 4).

## Other frozen numbers (set when their milestone lands, frozen on first measurement)
- Draft acceptance rate for MTP speedup: measured on Medion known-answer prompts + one code prompt (milestone 4); model-dependent, card-independent.
- Cost per dispatch on RADV: cited public source, never lower than measured on Medion (milestone 6).
- Card efficiency 0.70 and DDR4-3200 51.2 GB/s theoretical: conservative inputs fixed by MISSION.md milestone 6; measured DDR4 efficiency on Medion feeds the processor term.