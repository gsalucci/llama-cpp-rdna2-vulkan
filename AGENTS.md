# Read first

This repository is a mission: read `MISSION.md`, then `rdna2/STATE.md` and the last 40 lines of `rdna2/EVIDENCE.md`,
before doing anything else, in every session and after every compaction.

Rules that never bend (details in `MISSION.md` section 1): no ROCm or HIP anywhere; no Python; no `sudo`; never touch
the `llama-swap` container, lane containers, the RTX 3060 or the RTX 2080 SUPER; containers on x570 get
`--memory 8g --cpus 8`; the model runs only in Medion boxes; every RX 6600 speed number says "projected".
