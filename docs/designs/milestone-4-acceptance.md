# Milestone 4 acceptance scenarios (executable, written from the approved specification)

These are the end-to-end tests of the real goal: the rehearsal gate passes on the Medion box and every mission check is proven. They fail now (the gate is a stub) and define done. Each scenario names the command that runs it, the pass condition, and the evidence it leaves.

Conventions: gates exit on code, never on a pipe (MISSION.md:83). Logs land under rdna2/gate-runs/<stamp>/. Every claim copied verbatim from a run gets an rdna2/EVIDENCE.md entry.

## A1. The gate script exists and is wired into run-all

- Run: `bash harness/gates/rehearsal.sh` (the stub must be gone) and `bash harness/run-all.sh rehearsal` (single-gate mode, run-all.sh:22-25).
- Pass: rehearsal.sh is a real driver (not the "NOT IMPLEMENTED" stub); run-all invokes it and captures its stdout into rdna2/gate-runs/<stamp>/rehearsal.log; the gate's verdict line is the last line.
- Evidence: the run-all log path and the verdict line, quoted in the milestone EVIDENCE entry.

## A2. The divergence threshold is frozen before the gate can pass

- Run: with harness/thresholds.md still saying "NOT YET SET", invoke `bash harness/run-all.sh rehearsal`.
- Pass: the driver fails loudly (clear FAIL line, nonzero exit) because the threshold is unset; it does not launch the box run.
- After the pre-gate measurement phase (runs A and B) freezes the threshold (5e-4, p99-aligned): the same invocation proceeds past the threshold check.
- Evidence: the FAIL line before freezing, the frozen threshold line in thresholds.md, the EVIDENCE entry with the derivation and margin justification.

## A3. The pre-gate measurement freezes the threshold (runs A and B)

- Run: the pre-gate box runs: run A (processor-only llama-perplexity, `--save-all-logits /cache/m4/ref.kld`, `-c 4096`, the frozen reference text) then run B (processor-only, `--kl-divergence --kl-divergence-base /cache/m4/ref.kld`).
- Pass: run A writes the logits file and its cache key (build identity + text hash + n_ctx + n_vocab); run B prints the KL statistics block; the self-noise 99.0% KLD (p99) is recorded (expected 0, confirming determinism); the threshold (p99 + 5e-4 margin) is written to harness/thresholds.md with an EVIDENCE entry.
- Evidence: the statistics block lines copied verbatim, the logits file path and size in /cache, the cache key file.

## A4. The gate run executes run C and check 4 passes against the cached base

- Run: `bash harness/run-all.sh rehearsal` (the detached box run).
- Pass: run C (card run, processor flags except on the card, `-c 4096`, `--kl-divergence --kl-divergence-base /cache/m4/ref.kld`) prints the KL statistics block; its 99.0% KLD (p99) is under the frozen threshold; the gate greps for the context-mismatch error string (perplexity.cpp:1699-1702) and fails if present; the gate parses the statistics block and fails when the block is absent (the tool exits 0 even on failure, perplexity.cpp:2078).
- Evidence: the statistics block lines, the threshold comparison, the absence of the mismatch error, quoted in the EVIDENCE entry.

## A5. All 14 known-answer prompts are correct at temperature 0

- Run: the body's llama-server run (plain and MTP-on) serves the 14 prompts from harness/known-answers/prompts.tsv at temperature 0; the body writes /job/src/m4-artifacts/m4-answers.jsonl (one {id, answer} per prompt); the driver pulls it; harness/match-answers.ts matches against prompts.tsv.
- Pass: all 14 pass. Numeric answers match only as whole tokens or word boundaries (expected 391 must NOT match answer 3910); text answers are trimmed, case-insensitive.
- Evidence: the per-prompt pass/fail table, the raw answers, the matcher's verdict line.

## A6. The long-context buried-fact prompts answer correctly

- Run: KA-10 and KA-11 (the frozen long-text prompts) at temperature 0 on the server run; the load-time lines prove the 131,072-token caches allocate as planned.
- Pass: both buried facts are found. Conditional (stricter-only): if the speed probe extrapolates a 131,072-token prompt run feasible inside the gate's time budget, the 131k buried-fact prompt is required; allocation proof alone never passes when feasible.
- Evidence: the two answers, the cache-allocation load-time lines, the speed-probe extrapolation, quoted in the EVIDENCE entry.

## A7. The image prompts are read with the projector on the processor

- Run: the two BMP image prompts served through the server's image API (`/v1/chat/completions` with an image_url data-URI), `--no-mmproj-offload --mmproj`.
- Pass: both image descriptions are correct. (Fallback: per-image llama-cli, which adds two loads, noted against the load bound.)
- Evidence: the two answers, the server request shape, quoted in the EVIDENCE entry.

## A8. The graph split shows no operation outside routed experts on the processor

- Run: the phase-3 split-check run on the shipping (MTP-on) configuration, text-only prompt, `GGML_SCHED_DEBUG=2` and `-lv 5`.
- Pass: at least one `## SPLIT` line and a nonzero node count (an empty log cannot pass); every processor-side node (backend bracket lists CPU) is in harness/allowed-cpu-ops.txt (tensor node->name + backend bracket, name-plus-reason): routed-expert operations (regex `\.ffn_(up|down|gate|gate_up)_(ch|)exps`), token-embedding row lookups, n-gram table lookups. A shared expert (`*_shexp`) on the processor is a real failure.
- Evidence: the `## SPLIT` lines, the processor-side node list, the allowlist match, quoted in the EVIDENCE entry.

## A9. MTP speculative decoding produces byte-identical text and records the acceptance rate

- Run: the plain run and the MTP-on run (`--spec-type draft-mtp`, `--parallel 1`, fixed sequential prompt order, temperature 0) serve the 14 known-answer prompts plus one code prompt.
- Pass: the MTP-on text is byte-identical to the plain text (the pass condition). The draft acceptance rate is recorded (server per-request line, server-context.cpp:832-834) in thresholds.md's "Other frozen numbers" section, with per-prompt rates and the sample labelled. The card-memory delta and the system-memory delta are recorded separately from the plain run's numbers.
- Evidence: the byte-identical comparison, the acceptance-rate lines, the card and system deltas, quoted in the EVIDENCE entry.

## A10. Card memory stays under the 7.0 GiB budget (model-attributable)

- Run: nvidia-smi samples (`--query-gpu=memory.used,memory.total` and `--query-compute-apps`) around the MTP-on load; llama.cpp's memory logger (GGML_VK_MEMORY_LOGGER=1) on the phase-2 run.
- Pass: the model-attributable delta (whole-card memory.used delta minus foreign processes from the compute-apps list) is under 7.0 GiB (hard fail above). Whole-card usage and the logger device total are recorded separately (logger peak derived from the max "Total device:" line). The plan's 5.00 GiB weights-plus-caches number is cross-checked against llama.cpp's load-time buffer-size lines.
- Evidence: the nvidia-smi samples, the logger totals, the cross-check, quoted in the EVIDENCE entry.

## A11. The system memory stays under the box cap and the owner target

- Run: cgroup reads (memory.max, memory.current, memory.peak) during the plain and MTP-on runs.
- Pass: the measured working set is recorded against the box's actual cap (measured 12 GiB) and the owner target (20 GB = 18.6 GiB); the plan's 13.75 GiB system bound is recorded alongside; the MTP-on run's system footprint (including the MTP block's routed experts, ~0.29 GiB) is compared against both. If the cap kills the run, the milestone blocks per MISSION.md:40-41.
- Evidence: the cgroup readings, the cap value, the comparison, quoted in the EVIDENCE entry.

## A12. The NVIDIA-vs-RADV driver margin is written down

- Run: the logger device total versus the nvidia-smi whole-card usage delta (driver overhead plus compute buffers plus staging), plus the plan's 2.0 GiB headroom reasoning (rdna2/memplan.md:63-66).
- Pass: the write-down exists, references the plan's headroom, states the NVIDIA-only measurement limit, cites E21/TechPowerUp for the RX 6600 specs (not the contradictory E10), and is referenced from the EVIDENCE entry.
- Evidence: the write-down text and its EVIDENCE reference.

## A13. The memory plan is re-verified against the tightened system budget

- Run: `bash harness/run-all.sh memory-plan` (regenerates rdna2/memplan.md with the 18.6 GiB budget).
- Pass: the gate PASSes; the system line reads "13.75 GiB upper bound of the 18.6 GiB budget — FITS"; memory-plan.sh's verdict no longer says 24 GiB.
- Evidence: the regenerated memplan.md system line, the gate verdict, the EVIDENCE entry for the budget change.

## A14. STATE.md and EVIDENCE.md are updated and within limits

- Run: read rdna2/STATE.md and rdna2/EVIDENCE.md after the gate run.
- Pass: STATE.md has a milestone-4 section (nine checks compressed to per-check one-liners with evidence references), the divergence-threshold open problem resolved, the Next and Fixed-numbers sections updated (threshold frozen, acceptance rate recorded, the system-memory budget line changed from 24 GiB to 20 GB / 18.6 GiB); STATE.md stays under 150 lines; EVIDENCE.md has one entry per claim (date, exact command including the medion invocation and run id, where it ran, decisive lines copied verbatim), following the E19 granularity precedent, plus the E10 correction note and the build-run/closure-inventory entry including llama-server.
- Evidence: the STATE.md line count, the EVIDENCE entry list.

## How these run

A1-A2 and A13-A14 are local (x570, no model load): runnable now, and they fail now (stub gate, unset threshold, stale budget lines). A3-A12 need the Medion box and the model: they run as the pre-gate measurement phase (A3) and the gate run (A4-A12), with their decisive lines pulled into rdna2/gate-runs/ and quoted in EVIDENCE.md. The whole set is the milestone 4 definition of done; the gate exits 0 only when every scenario passes.