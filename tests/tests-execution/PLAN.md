# Execution plan: Terminal-Bench, Linux, agentic coding, coding

How to evaluate the six `llama-manager` presets with the official, current
harnesses on the RX 6600. Nothing here runs automatically; this file is the
plan to approve before execution.

## Scope

Presets: `unsloth-flint-iq2xxs` (default), `ista-qwen4-iq2s`,
`ukisai-qwen4-iq2xxs`, `tiel-coder-q3xl`, `ling-3.0-tiny-q4km`,
`minicpm5-15b-a2.5b-q4km`.

Rules kept from the mission: no ROCm/HIP, no sudo, one llama-server at a
time on port 18123, Flint default stopped during the runs and restarted
after. Docker runs the task containers; model inference stays on the RX 6600
through the local llama-server.

## Official tooling (checked 2026-12-19)

- **Harbor 0.30.0** (pip `harbor`): the current official runner for
  Terminal-Bench. `tb` (terminal-bench 0.2.18) still exists for the old core
  set. Install both outside the repo:
  `pip install --target ~/.cache/llama-tests/hb-py harbor`
  `pip install --target ~/.cache/llama-tests/tb-py terminal-bench`
- Official datasets in the Harbor registry:
  - **Terminal-Bench 2.1** (latest): `terminal-bench/terminal-bench-2-1`
  - Terminal-Bench v1 core (fallback): `terminal-bench/terminal-bench`
  - **SWE-bench Verified**: `swe-bench/swe-bench-verified`
  - **Aider Polyglot**: `aider/aider-polyglot`
  - **LiveCodeBench**: `livecodebench/livecodebench`
  - Optional: `usaco/usaco`, `quixbugs/quixbugs`, `algotune/algotune`,
    `deveval/deveval`, `evoeval/evoeval`
- Agents built into Harbor: `terminus-2` (Terminal-Bench default style),
  `swe-agent` / `mini-swe-agent` (SWE-bench), `aider` (Polyglot),
  `opencode`, `oracle` (reference solution, for harness sanity checks).

Check the registry at any time with:
`PYTHONPATH=~/.cache/llama-tests/hb-py harbor dataset list --limit 1000`

## Common invocation

```bash
export OPENAI_API_KEY=dummy
export PYTHONPATH=~/.cache/llama-tests/hb-py
H=~/.cache/llama-tests/hb-py/bin/harbor

# always one preset at a time:
llama-manager start --preset <preset-id> --port 18123 \
  --state-dir /tmp/harbor-state --no-download
$H run -d <dataset> \
  -m openai/<preset-alias> --base-url http://127.0.0.1:18123/v1 \
  --api-key-name OPENAI_API_KEY \
  -a <agent> -n 1 -k 1
llama-manager stop --state-dir /tmp/harbor-state
```

Aliases: `flint-40b`, `qwen4-35b-a3b` (ISTA and Swift), `tiel-coder-35b`,
`ling-3.0-tiny`, `minicpm5-15b-a2.5b`.

Pin the dataset snapshot in the results (Harbor prints the resolved
`org/name@sha256:...`): do not compare runs across different snapshots.

## Suite A - Terminal-Bench 2.1 (agentic terminal)

Official full set is ~89 tasks across SE, debugging, sysadmin, security,
data science, scientific computing, data querying. On this card a full run
per model is too slow (agent timeouts up to 2 hours per task), so run a
fixed stratified sample:

- Tier 1 (smoke): 6 tasks, 1 per category where possible.
- Tier 2 (standard): 12 tasks, 2 per category.
- Tier 3 (full): all tasks, overnight/weekend.

Pick the sample after `harbor download` and freeze the exact task names in
this file, so every preset runs identical tasks:

```bash
$H download terminal-bench/terminal-bench-2-1   # inspect task metadata
$H run -d terminal-bench/terminal-bench-2-1 \
  -i '<task-glob>' -l 12 \
  -m openai/<alias> --base-url http://127.0.0.1:18123/v1 \
  --api-key-name OPENAI_API_KEY -a terminus-2 -n 1 -k 1
```

## Suite B - Linux knowledge

There is no standalone official "Linux knowledge" benchmark; the official
Linux tasks are Terminal-Bench tasks. Use:

1. The TB 2.1 tasks whose metadata lists `sysadmin`, `security` or
   `debugging` as category (same dataset as Suite A, filtered with
   `--include-task-name`).
2. A fixed v1 core Linux set, which needs no Harbor auth and exercises
   shell, permissions, services and crypto:
   `openssl-selfsigned-cert`, `nginx-request-logging`,
   `configure-git-webserver`, `cron-broken-network`, `fix-permissions`,
   `git-multibranch`, `build-initramfs-qemu`.

```bash
PYTHONPATH=~/.cache/llama-tests/tb-py ~/.cache/llama-tests/tb-py/bin/tb run \
  -d terminal-bench-core==0.1.1 \
  -t openssl-selfsigned-cert -t nginx-request-logging \
  -t configure-git-webserver -t cron-broken-network -t fix-permissions \
  -t git-multibranch \
  -m openai/<alias> --agent terminus \
  -k api_base=http://127.0.0.1:18123/v1 \
  --n-concurrent 1 --n-attempts 1
```

## Suite C - Agentic coding

SWE-bench Verified (official, 500 tasks). Run a fixed 20-task sample first;
increase only for finalists. The agent needs many turns and long context:
our presets serve 131072-262144, fine for this sample.

```bash
$H run -d swe-bench/swe-bench-verified -l 20 \
  -m openai/<alias> --base-url http://127.0.0.1:18123/v1 \
  --api-key-name OPENAI_API_KEY -a swe-agent -n 1 -k 1
```

Optional agentic sets, only if time allows: `openai/swe-lancer-diamond-all`
(expensive), `appworld/appworld-test` (tool use, not coding).

## Suite D - Coding (non-agentic)

Aider Polyglot (official, 225 exercises across languages):

```bash
$H run -d aider/aider-polyglot \
  -m openai/<alias> --base-url http://127.0.0.1:18123/v1 \
  --api-key-name OPENAI_API_KEY -a aider -n 1 -k 1
```

Optional: `livecodebench/livecodebench` (latest), `usaco/usaco`,
`quixbugs/quixbugs`, `algotune/algotune`.

## Run matrix and time budget

| Tier | Suites | Per preset (est.) | Whole matrix (6 presets) |
|---|---|---|---|
| 1 smoke | TB2.1 6 tasks + 6 Linux core + SWE 5 + Polyglot 20 | 1-3 h | ~6-18 h |
| 2 standard | TB2.1 12 + SWE 20 + full Polyglot | 4-10 h | ~1-2.5 days |
| 3 full | TB2.1 all + SWE 500 | 1-3 days | weeks |

Estimates assume Docker images cached and 22-122 tok/s. Shortcut: run
Tier 1 on all six, then Tier 2 only on the best two or three; stop any
preset that fails Tier 1 badly (e.g. below 20% on TB).

## Results storage

- Commit: this plan, the frozen task lists, the aggregation tables
  (`tests/tests-execution/*.md` or `.csv`), and small `results.json`
  summaries.
- Do not commit: Docker layers, Harbor job dumps, model files. Keep raw
  job dirs under `~/.cache/llama-tests/harbor/`.
- One directory per run:
  `tests/tests-execution/results/<date>/<suite>/<preset>/summary.md`
  with dataset snapshot, agent, flags, task pass/fail, failure mode.

Aggregation table (to fill after the runs):

| Preset | TB2.1 | Linux | SWE-Verified | Polyglot |
|---|---|---|---|---|
| flint | - | - | - | - |
| ista | - | - | - | - |
| swift | - | - | - | - |
| tiel | - | - | - | - |
| ling-3.0-tiny | - | - | - | - |
| minicpm5 | - | - | - | - |

## Validation and caveats

- Sanity-check the harness once with `-a oracle` on a single task: it must
  pass. If it fails, the harness, not the model, is broken.
- One attempt per task: scores are indicative. Reasoning models can burn the
  whole agent budget thinking; that counts as a failure here.
- Gen speed varies 10-20% between runs; compare presets within the same day.
- Do not compare these numbers with official leaderboard entries: different
  sample sizes and agent versions.

## Open questions to confirm before running

1. Tier 1 on all six first, or go straight to Tier 2?
2. Linux suite: TB 2.1 categories only, or also the v1 core list above?
3. SWE-bench Verified sample size: 5 / 20 / 50?
4. Aider Polyglot full or 20-exercise smoke first?
