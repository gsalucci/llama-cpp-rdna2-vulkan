# Terminal-Bench subset on the RDNA2 presets

What was tested, how, and what the numbers mean. Results table:
`rdna2/PRESETS.md` (Terminal-Bench subset column) and the bottom of this file
once the full run completes.

## Harness

- Tool: `terminal-bench` (pip package, installed outside the repo in
  `~/.cache/llama-tests/tb-py`), CLI `tb`.
- Dataset: `terminal-bench-core` 0.1.1, the only terminal-bench task set in
  the public registry at test time (the 2.x task set was not available there).
  80 tasks in the dataset; we run a fixed 4-task subset.
- Agent: `terminus` (the harness's own terminal agent), running inside the
  task's Docker container.
- Model endpoint: the local `llama-server` preset, OpenAI-compatible
  `http://127.0.0.1:18123/v1`, `-m openai/<preset alias>`.
- Execution: Docker, `--n-concurrent 1 --n-attempts 1` (one attempt per task).

## Tasks

| Task id | What it checks |
|---|---|
| `hello-world` | create `hello.txt` with exact content; shell basics |
| `fibonacci-server` | run a small HTTP service with a Fibonacci endpoint |
| `openssl-selfsigned-cert` | generate a self-signed certificate and key files |
| `heterogeneous-dates` | parse mixed date formats and produce normalized output |

These four are short and cover shell use, a server, crypto tooling and data
handling. They are a smoke subset, not the full benchmark.

## Per-preset server flags

Each preset runs with its shipped manager defaults (see `rdna2/GUIDE.md`
section 5 and `rdna2/PRESETS.md`), on port 18123 with a temporary state dir:

- Flint IQ2_XXS: 262144 ctx, q4_0 KV, MoE cache 3072, `-b 4096 -ub 2048`,
  ngram-map-k.
- Qwen4 ISTA IQ2_S / Swift IQ2_XXS: 262144 ctx, q4_0 KV, cache 1664,
  `-b 4096 -ub 768`, draft-mtp.
- Tiel-Coder Q3_K_XL: 229376 ctx, q4_0 KV, cache 2048, `-ub 1024`,
  draft-mtp, `--fit off`.
- Ling-3.0-tiny Q4_K_M: 131072 ctx, q4_0 KV, full offload, `-ub 512`.
- MiniCPM5-15B-A2.5B Q4_K_M: 262144 ctx, q4_0 KV, cache 1664,
  `-b 4096 -ub 2048`.

## Reproduce

```bash
# one preset at a time, on port 18123:
llama-manager start --preset <preset-id> --port 18123 --state-dir /tmp/tb-state --no-download
OPENAI_API_KEY=dummy PYTHONPATH=~/.cache/llama-tests/tb-py tb run \
  -d terminal-bench-core==0.1.1 \
  -t hello-world -t fibonacci-server -t openssl-selfsigned-cert -t heterogeneous-dates \
  -m openai/<preset-alias> --agent terminus -k api_base=http://127.0.0.1:18123/v1 \
  --n-concurrent 1 --n-attempts 1
llama-manager stop --state-dir /tmp/tb-state
```

## Metric

A task is resolved only if all its tests pass in the container. Accuracy is
resolved / 4. Single attempt per task: a failure can be model behavior, a
harness timeout, or a Docker/build problem, so the per-task failure mode is
recorded next to the score.

## Caveats

- Small subset, one attempt: indicative only. Not comparable to official
  Terminal-Bench 2.x leaderboard numbers (different task set and protocol).
- The reasoning models sometimes hit the task's agent timeout while still
  thinking; that counts as a failure in this table.
- Docker images and the harness are outside the repo; no repo code is used
  to run the models. The `tests/` file documents the run only.
