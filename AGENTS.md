# Read first

This repository is a mission: read `MISSION.md`, then `rdna2/STATE.md` and the last 40 lines of `rdna2/EVIDENCE.md`,
before doing anything else, in every session and after every compaction.

Rules that never bend (details in `MISSION.md` section 1): no ROCm or HIP anywhere; no Python; no `sudo`; never touch
the `llama-swap` container, lane containers, the RTX 3060 or the RTX 2080 SUPER; containers on x570 get
`--memory 8g --cpus 8`; the model runs only in Medion boxes; every RX 6600 speed number says "projected".

Documentation language: **English from 2026-12-16** (owner instruction;
applies to all repo documentation written from now on — existing docs
were translated the same day). Chat replies follow the user's language.

## Owner directive 2026-12-13 — speed goal, full autonomy (supersedes the restrictions above where they conflict)

The owner orders, verbatim in substance: do everything autonomously and do
not ask questions until the goal is reached; the model must run at an
acceptable speed, **at least 20 tokens/second** (currently ~2 tok/s), truly
usable; take patches from Strata or from any local project reachable, modify
whatever is needed; use SSD offload, RAM, GPU and VRAM, whatever it takes;
the only objective is the fastest usable run.

For this goal only, the following mission restrictions are lifted by the
owner: the model may run on x570 (not only in Medion boxes); the RTX 3060
and RTX 2080 SUPER may be used; x570 container `--memory`/`--cpus` caps may
be raised as needed; local projects (Strata, others on this machine) may be
read and their patches/code taken. Still in force unless the owner says
otherwise: no ROCm/HIP, no Python in written code, no `sudo`, download
allowlist, and every RX 6600 speed number must still say "projected"
(measurements on other hardware are measurements of that hardware).
The serving `llama-swap` container must not be stopped in a way that kills
this session mid-work; prefer a separate instance for experiments.
