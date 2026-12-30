# BASELINE — Qwen4-35B-A3B (qwen4) on Basalt

Status: measured, but **API-level only**. No source build, no config change, no profiler.
All figures below come from the running server's own `timings` object, not from `basalt-bench`.

## Environment as served (read from the live server, not assumed)

| Item | Value | Source |
|---|---|---|
| Model id / path | `qwen4` — `/home/prem/Project/basalt/models/Qwen4-35B-A3B-NVFP4.basalt` | `/v1/models`, `/props` |
| GPUs | 1, gpu_ids `[0]` | `/v1/models` -> `basalt` |
| KV | `int8` (server-supported: fp16, int8, nvfp4, k8v4, k8v5) | `/v1/models` |
| Context | `max_context` 524288, `n_ctx` 524288 | `/health`, `/props` |
| Slots | `total_slots: 1` | `/props` |
| API key | none (`api_key: false`) | `/health` |
| Build / version | **unknown** — no shell access to the host | — |
| GPU model, VRAM, power | **not measured** — requires `nvidia-smi` on the host | — |

Unverified: the brief specifies an RTX 5080 with 16 GB. Nothing in the API identifies the card,
so this baseline is attributed to "the running qwen4 server", not to a confirmed 5080.

## Method

- Endpoint: `POST /v1/chat/completions`, `model=qwen4`, `temperature=0` (greedy), `reasoning_effort=none`,
  `max_tokens=384`.
- Prompts are randomised filler, unique per run, so `cache_n` was 0 on every sample — no prompt-cache credit.
- One warm-up request (2K prompt, 64 tokens) precedes the matrix.
- 3 repetitions per context size; median reported. Machine otherwise idle, single request at a time.
- Harness: `~/basalt_bench/bench2.py`; raw rows in `~/basalt_bench/baseline2.json`.

## Prefill and decode vs context (single stream, 3 reps, median)

| Context (actual prompt tokens) | Prefill tok/s | Decode tok/s |
|---|---:|---:|
| ~3.9K (3,923-3,936) | 14,674 | 363 |
| ~15.7K (15,661-15,693) | 16,273 | 370 |
| ~62.6K (62,548-62,596) | 16,079 | 279 |

Per-repetition decode values: 4K 367/285/363, 16K 400/370/332, 64K 279/303/214. Decode is noisy
because greedy output hit EOS early on some runs (201-384 tokens generated), so treat decode as
+/-10% and prefill as solid.

Observations: prefill rises from ~14.7K at 4K to ~16.1-16.3K beyond 16K, i.e. it is not degrading at
long context on this config. Decode holds ~363-370 tok/s to 16K, then falls ~23% by 64K, consistent
with KV reads growing with context.

## Concurrency (192-token cap, 2K prompts)

| Concurrent requests | Wall | Per-request decode tok/s | Reading |
|---:|---:|---|---|
| 1 | 0.67 s | 374 | baseline |
| 4 | 2.25 s | 379, 366, 317, 387 | queueing, no per-request slowdown |
| 8 | 4.27 s | 407-458, 347-385 | queueing; wall grows to 4.3 s |

Per-request decode speed holds near 370 while wall time scales with the number of requests, which is
the signature of serialised execution rather than parallel batching. `total_slots: 1` agrees: the
server is admitting one request at a time, so 4 and 8 "concurrent chats" are being queued.
Aggregate throughput is therefore flat (~310-375 tok/s) instead of scaling.
Consequence for the 1-8 chat goal: real concurrency needs more slots (`--max-running`, cells from the
KV pool), which is a start-up setting this session cannot change.

## Not measured, and why

- VRAM / RAM use, GPU power draw : needs `nvidia-smi` on the host. No shell access.
- 4K/16K/64K prefill and 1/4/8 decode via `basalt-bench` : the binary exists only on the host build.
- Quality reference sample (20 fixed prompts) : deferred until a code change exists to gate.
- Any statement about how this compares to a build on a confirmed RTX 5080 at 16 GB : unsupported.

## Reproduce

```sh
cd ~/basalt_bench && python3 bench2.py && python3 conc.py
```
