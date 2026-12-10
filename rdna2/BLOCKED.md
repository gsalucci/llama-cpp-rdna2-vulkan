# BLOCKED — gates that cannot pass with the evidence available

Per MISSION.md:40-41: a problem that cannot be closed is written down here and the milestones that do not
depend on it move on. Each entry names what is blocked, what was tried, and what would unblock it.

## Speed-projection gate: 25 tokens per second is not reachable (open since 2026-12-10)

**The gate.** MISSION.md:158 requires `harness/project.ts` to project at least 25 tokens per second of
generation on the RX 6600 for the chosen build with the shipped defaults, after a 4,096-token prompt.
MISSION.md:17 lists 25 tok/s as a non-negotiable owner requirement.

**Why it cannot pass.** The projection is anchored on the measured Medion generation speed (E30, 5.53 tok/s
under `-cmoe`), because the mission's memory-bandwidth formula over-predicts by about 11x: the `-cmoe` routed
experts run on the processor and each token's expert matmuls are bound by processor compute, not by DDR reads
(E32). Both offload splits that fit the 7 GiB card budget fall far short:

| config | card use | projected generation | source |
|---|---|---|---|
| `-ngl 42 -cmoe` (shipping) | 5.00 GiB | 5.3 tok/s, PROJECTED | E32 |
| `-ngl 16` (experts on card) | 6.78 GiB | ~9-10 tok/s, PROJECTED | E33 |

25 tok/s needs 40 ms/token; the processor-bound expert compute alone is ~110 ms/token for the 25 blocks that
stay off the card on a Medion-class processor (E33). The binding constraint is the card budget: the model is
~14 GiB at IQ3_XXS, so at most about half the blocks fit on the card with their experts.

**What was tried.** Milestone 6's optimization loop (E31, E32): the card-side hypotheses (integer dot-product
path, op fusion) produced no clear repeatable effect on generation, consistent with processor-bound generation;
the dispatch counter (the mission's main lever) is blocked by a latent upstream perf-logger bug (E31), so the
dispatch cost is an estimate, not a measurement. The target machine is never reachable, so no RX 6600
measurement can close this.

**What would unblock it.** One of:
1. A larger card budget (the owner's cap is 7 GiB of the 8 GB card); more blocks fit on the card with their
   experts, moving generation toward card-bound.
2. A faster target processor than the assumed DDR4-3200 / Ryzen-3700X-class platform (the target's processor is
   unknown, MISSION.md:144).
3. The owner accepting a lower generation speed and relaxing the 25 tok/s requirement.

**Status.** Milestones 7 (flake) and 8 (report) do not depend on this gate and proceed. Milestone 7 ships the
memory-approved plan flags and reports the finding (E33); the offload split and budget choice is the owner's.

**Owner decision 2026-12-10:** "it's okay, we'll test on the actual hardware." The 25 tok/s requirement stands
on paper (this entry stays open), but the owner accepts the projected figures for now and will measure real
generation speed on the RX 6600 when the card is in hand. No action until then; the measured number replaces
the projection in `rdna2/REPORT.md` section 4 when it exists.