# Overnight results (2026-12-19)

Executed by the plan in `PLAN.md`. One attempt per task, one model at a time on
the RX 6600, greedy sampling, manager defaults per preset.

## Suites and sample sizes

| Suite | Dataset (official) | Tasks run | Notes |
|---|---|---|---|
| Terminal-Bench 2.1 | `terminal-bench/terminal-bench-2-1` (89 tasks) | 3: `overfull-hbox` (debugging, easy, 750s), `fix-git` (SE, easy, 900s), `git-multibranch` (sysadmin, medium, 900s) | agent `terminus-2` |
| Linux core | `terminal-bench-core` 0.1.1 | 4: `hello-world`, `openssl-selfsigned-cert`, `heterogeneous-dates`, `fibonacci-server` | agent `terminus` |
| Coding | `aider/aider-polyglot` | 8 requested, 6 completed | agent `aider`; 2 trials ended `RewardFileNotFoundError` |
| Agentic coding | `swe-bench/swe-bench-verified` | 1: `matplotlib__matplotlib-14623` | agent `swe-agent` |

## Results

| Preset | TB 2.1 (3) | Linux core (4) | Polyglot (6) | SWE-V (1) |
|---|---|---|---|---|
| `unsloth-flint-iq2xxs` | 1/3 | 1/4 | 0/6 | 0/1 |
| `ista-qwen4-iq2s` | 2/3 | 3/4 | 0/6 | 0/1 |
| `ukisai-qwen4-iq2xxs` | **3/3** | 2/4 | 0/6 | 0/1 |
| `tiel-coder-q3xl` | 0/3 (server connection errors) | 0/4 (server connection errors) | 0/6 | 0/1 |
| `ling-3.0-tiny-q4km` | 1/3 | **4/4** | 0/6 | 0/1 |
| `minicpm5-15b-a2.5b-q4km` | 2/3 | 2/4 | 0/6 | 0/1 |
| `zaya1.5-8b-diffusion-q4km` | 1/3 | 3/4 | 0/6 | 0/1 |
| `lfm2.5-24b-a2b-qad-q4` | 1/3 | 2/4 | 0/6 | 0/1 |

## Per-task detail

### Terminal-Bench 2.1

| Preset | overfull-hbox | fix-git | git-multibranch |
|---|---|---|---|
| flint | timeout | timeout | pass |
| ista | timeout | pass | pass |
| swift | pass | pass | pass |
| tiel | server error | server error | server error |
| ling-3.0-tiny | timeout | pass | timeout |
| minicpm5 | timeout | pass | pass |

### Linux core (terminal-bench-core 0.1.1)

| Preset | hello-world | openssl | heterogeneous-dates | fibonacci-server |
|---|---|---|---|---|
| flint | pass | timeout | timeout | fail |
| ista | pass | pass | fail | pass |
| swift | pass | fail | fail | pass |
| tiel | server error | server error | server error | server error |
| ling-3.0-tiny | pass | pass | pass | pass |
| minicpm5 | pass | fail | pass | fail |

The first rerun attempt was invalid (the script did not export `OPENAI_API_KEY`,
so litellm failed before reaching the server); it was fixed and rerun. Tiel's
llama-server connection died on every task, same as in TB 2.1.

### Polyglot

All six presets: 0 passes out of 6 completed exercises (`dot-dsl` python,
`error-handling` go, `affine-cipher` java, `resistor-color` javascript,
`scale-generator` javascript, `go-counting` python), 2 exercises missed the
reward file. The aider edit format is a known weak spot for small models, so
this measures "works with aider" more than raw coding ability.

### SWE-bench Verified

All six presets failed the same task (`matplotlib__matplotlib-14623`).
Single task, no patch accepted: not enough data to separate models.

## Linux matrix (partial, stopped)

Runs on 2026-12-20/21/22; the first two were stopped on owner request to rest the GPU, the last completed LFM's TB Linux. One attempt per task.

| Preset | TB 2.1 Linux (14) | v1 core (8) |
|---|---|---|
| `unsloth-flint-iq2xxs` | 2/14 (14%) | 1/8 (13%) |
| `ukisai-qwen4-iq2xxs` | **5/14 (36%)** | **4/8 (50%)** |
| `ling-3.0-tiny-q4km` | 0/14 (0%) | 1/8 (13%) |
| `zaya1.5-8b-diffusion-q4km` | 1/14 (7%) | 1/8 (13%) |
| `lfm2.5-24b-a2b-qad-q4` | 1/14 (7%) | 1/8 (13%) |

Details:
- TB Linux passed: Flint `sanitize-git-repo`, `vulnerable-secret`; Swift also `configure-git-webserver`, `fix-code-vulnerability`, `git-multibranch`; ZAYA `configure-git-webserver`; LFM `configure-git-webserver`; Ling none.
- Core passed: Flint `fix-permissions`; Swift `conda-env-conflict-resolution`, `oom`, `tmux-advanced-workflow`, `fix-permissions`; Ling `conda-env-conflict-resolution`; ZAYA and LFM `fix-permissions`.
- Most failures are agent timeouts or parse errors, not wrong answers: these tasks are long for 25-122 tok/s local models. Several suite runs hit the 1.5 h wall-clock cap and stopped early.
- Single attempt, small sample: differences of one or two tasks are noise.

## Caveats

- Tiel's TB 2.1 run lost the server connection on all three tasks
  (`litellm.InternalServerError`). Treat it as "not safely usable at
  229376 context under agentic load" until reproduced with a smaller
  context/cache.
- Agent timeouts count as failures. Slow models (minicpm5 at ~27 tok/s)
  are penalized by the fixed task timeouts.
- One attempt per task and tiny samples: differences of one task are noise.
- Polyglot and SWE-bench single-task numbers are indicative only.
