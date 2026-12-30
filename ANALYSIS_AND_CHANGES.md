# Analysis and applied changes — Qwen4-35B-A3B on one RTX 5080

What was measured on this host, what conclusion each measurement supported, and exactly what was
changed as a result. Everything here traces to a run recorded in `BASELINE.md`, `RESULTS.md` or
`TUNING_LOG.csv`, or to a commit on `rtx5080-qwen4`.

Host: HP OMEN 35L, RTX 5080 16,303 MiB (sm_120), driver 595.112.07, 360 W cap (250 W minimum),
24-core Intel Core Ultra 9 285K, 61 GiB RAM, PCIe 5.0 x16. CUDA toolkit 13.1.115. Model:
Qwen4-35B-A3B in NVFP4, adapter `qwen4exp`, KV int8, 524,288-token context.

Status up front: every change below is configuration, build recipe or tooling. No engine source
code has been modified yet. Source specialization was gated behind Steps 1-2 and profiling, and has
not started.

---

## 1. What was analysed

### 1.1 The build: v0.11.0 prebuilt against v0.12.0 from source

Method: the same benchmark command on both binaries, `basalt-bench -p 4096,16384,65536 -t
conv,struct,prose -r 3 --kv int8 --max-context 524288`, on the same host and model file.

| Metric | v0.11.0 prebuilt | v0.12.0 source | Change |
|---|---:|---:|---:|
| Prefill 4K | 18,134 tok/s | 19,097 | +5.3% |
| Prefill 16K | 22,000 | 22,724 | +3.3% |
| Prefill 64K | 21,236 | 22,127 | +4.2% |
| Decode conversation | 396 | 436 | +10.1% |
| Decode structured | 906 | 947 | +4.5% |
| Decode prose | 351 | 343 | -2.3% |

Conclusion: build from source and use it. Caveat carried in `BASELINE.md`: the engine version and
the CUDA toolchain changed together (prebuilt used 13.0.88, our build 13.1.115), so this gain is
not attributable to either one alone.

Related finding: the project already targets `sm_120` by default, so an explicit
`CMAKE_CUDA_ARCHITECTURES=120` was not needed for this result. Binaries land in `bin/` at the source
root, not in `build/`. There is no `basalt-probe` in v0.12.0; it was removed in v0.8.0, so `bin/basalt-bench`
is the measurement entry point.

### 1.2 Expert and weight streaming path: `ple-io ram`

Method: three interleaved trials, three repetitions each, default (`direct`) against `ram`, so
run-order drift could not favour either side. Means plus or minus standard deviation across trials.

| Metric | default | `ple-io ram` | Change |
|---|---:|---:|---:|
| Prefill 4K | 19,025 ±195 | 21,957 ±80 | +15.4% |
| Prefill 16K | 22,631 ±22 | 23,815 ±29 | +5.2% |
| Prefill 64K | 22,029 ±74 | 21,979 ±48 | -0.2% |
| Decode conversation | 431 ±14 | 435 ±13 | +1.0% |
| Decode structured | 933 ±1 | 933 | 0.0% |
| Decode prose | 346 ±9 | 350 ±3 | +1.2% |

Noise floor from the same trials: 0.1% at prefill 16K, 0.3% at 64K, 1.0% at 4K, 0.1% structured,
2.6% prose, 3.2% conversation. Decode differences therefore sit inside noise.

Conclusion: adopt for prefill. It is a prefill win, not a decode win, and the 4K figure is partly
first-request warmth rather than steady state. An earlier claim of +10.1% conversation decode from
this flag was wrong and is retracted in `RESULTS.md`.

### 1.3 GPU power limit: 300 / 330 / 360 W

Method: `nvidia-smi -pl` at each cap, benchmark at `-r 3` each time, 360 W restored afterwards.

| Cap | Prefill 4K / 16K / 64K | Decode conv / struct / prose | Peak draw |
|---|---|---|---:|
| 300 W | 18,994 / 22,103 / 21,299 | 409 / 926 / 339 | 304.33 W |
| 330 W | 18,933 / 22,460 / 21,641 | 451 / 938 / 332 | 336.57 W |
| 360 W | 19,166 / 22,557 / 22,003 | 414 / 928 / 338 | 362.69 W |

Conclusion: keep 360 W. Prefill gains only 2-3% from 300 to 360 W and decode shows no trend; the
330 W conversation spike was traced to a 63.3% speculative acceptance rate in that run, not to
power. No power change was applied.

### 1.4 Speculation window: 4 / 6 / 10 / 12 against the default 8

Method: decode-only, five repetitions per run, two interleaved trials per window.

| Test | default | spec 4 | spec 6 | spec 10 | spec 12 |
|---|---:|---:|---:|---:|---:|
| Decode conversation | 416 | 411 | 405 | 437 | 425 |
| Decode structured | 930 | **797 (-14.3%)** | 931 | 931 | 935 |
| Decode prose | 340 | 344 | 339 | 350 | 347 |

Conclusion: change nothing. `spec 4` is a reproducible 14.3% structured-decode regression, and the
apparent `spec 10` gain is inside the 10.5 tok/s trial-to-trial spread. The useful insight: `spec 4`
had the highest acceptance rate of any window (96.7-97.0%) and was still much slower, so acceptance
rate alone does not predict decode speed; the window governs tokens per verification.

### 1.5 Concurrency: the server was serving one request at a time

Method: requests through the OpenAI-compatible API, 256-token outputs, temperature 0, unique nonce
per request to defeat prompt caching, three waves per concurrency level, then the entire exercise
repeated a second time with two passes per arm, alternating arms.

Aggregate decode throughput, six waves pooled per level in the repeat:

| Concurrent chats | slots=1 | `max-running: 8` | Change | Per-chat speed, base → ours |
|---|---:|---:|---:|---:|
| 1 | 353.1 | 341.5 | -3.3% (inside noise) | 338 → 320 |
| 2 | 335.2 | 476.1 | +42% | 206 → 235 |
| 4 | 298.7 | 692.0 | +132% | 96 → 181 |
| 8 | 298.6 | 1,009.5 | **+238% (3.38×)** | **50 → 131 (+161%)** |

Aggregate columns are the repeat, pooled over six waves per level. The per-chat column is from the
first measurement pass, because the repeat recorded per-chat speed only at eight chats (49.8 and
50.8 tok/s against 131.1 and 131.6), where it confirms the 2.6× figure. Level 1 per-chat excludes
the cold first request in both cases.

Conclusion: adopt. The original behaviour was pure serialisation: aggregate throughput was flat near
300 tok/s whether one or eight chats were open, while each individual chat degraded from 353 to 50
tok/s. With eight slots the machine keeps working between tokens. Single-stream costs roughly 3%,
far below the 2.6× per-chat gain at eight chats.

### 1.6 Zero-OOM check under real prompt length

Method: eight concurrent requests with long prompts, VRAM sampled once per second during the run.

| Load | Result | Peak VRAM | Peak RAM |
|---|---|---:|---:|
| 1 request, 31.5K prompt | 1/1 ok | 15,185 MiB | 29 GiB |
| 8 concurrent, 6.4K prompts | 8/8 ok | 15,233 MiB | 29 GiB |
| 8 concurrent, 31.5K prompts | 8/8 ok, 17,901 tok/s aggregate prefill | 15,203 MiB | 29 GiB |

Conclusion: the KV pool is preallocated, so slots add essentially no VRAM; eight concurrent 31.5K
prompts sit within 50 MiB of a single one. Still unproven: eight requests that each genuinely fill
524,288 tokens of context, where only about 1.0 GiB of headroom remains.

### 1.7 Output quality, and why exact-text comparison cannot be used here

Method: four fixed prompts at temperature 0, 128 tokens, run on both configs; then the identical
baseline config run twice and compared against itself.

Result: the deterministic prompts (a prime list, a JSON object) came back byte-identical on every
run. The two free-form prose prompts differed on every run, including baseline against itself, with
mean three-word-shingle similarity 0.543 between two runs of the same config and 0.022 on one
prompt. The eight-slot config scored 0.678 and 0.513 against those same baseline runs, which is the
same range.

Conclusion: this engine is not deterministic at temperature 0, so any quality gate must compare
facts and structure rather than exact strings. Nothing in the comparison suggests the eight-slot
config degrades output. This also means the Step 1 quality reference cannot be stored as expected
text and diffed; it has to be a semantic check.

### 1.8 Community and upstream research

Purpose: find out whether the remaining headroom was in kernels or in configuration.

Findings that shaped decisions:

- The RTX 5080 kernel patches circulating in forks are largely already merged upstream in v0.12.0
  (verified #1293, #1290, #1227, #1284 in this tree's history), which plausibly explains why this
  host measures above older public runs on the same card.
- A published RTX 5080 field config corroborates the direction taken here: resident experts,
  VRAM and RAM reserves, and a large gain from serving concurrent chats rather than one at a time.
- Reported field results show RAM-resident experts far ahead of SSD-resident experts, which is the
  same trade-off `ple-io ram` addresses.
- Ideas measured and rejected elsewhere match our own negative results: deeper speculation, fused
  router variants, L2 prefetch tweaks, 6 lanes instead of 8, 16K prompt chunks, fp16 KV against
  int8. One long-prompt interleaving experiment is shipped disabled in its fork because it crashed
  under real traffic.
- Public absolute numbers for this model and card range from roughly 280 to 741 tok/s depending on
  preset, pack and protocol, so cross-source comparisons are unreliable and every number in this
  document was measured on this host.

Conclusion: remaining gains are in configuration and scheduling, not kernels. That is why the
largest single result in this project is a server setting, not a code change.

---

## 2. What was changed, exactly

### 2.1 `basalt_config.rtx5080.json` — two settings added to the previously serving config

```json
{
  "version": 2,
  "models": [
    {
      "model": "/home/prem/Project/basalt/models/Qwen4-35B-A3B-NVFP4.basalt",
      "alias": "qwen4",
      "gpu": 0,
      "kv": "int8",
      "max-context": 524288,
      "ple-io": "ram",
      "max-running": 8
    }
  ],
  "server": {
    "host": "192.168.0.204",
    "port": 9000
  }
}
```

Against the config that was serving before this work (`kv: int8`, `max-context: 524288`, `gpu: 0`),
exactly two keys were added:

| Key | Value | Measured effect | Evidence |
|---|---|---|---|
| `ple-io` | `ram` | Prefill +15.4% at 4K, +5.2% at 16K, no change at 64K; decode unchanged | 1.2 above |
| `max-running` | `8` | 3.38× aggregate decode and +161% per-chat speed at 8 chats; -3.3% single stream | 1.5 above |

No other key was changed. `kv`, `max-context` and `gpu` are exactly what was already in service.

### 2.2 `run-server.sh` — one command to start the server on the tuned config

```bash
#!/usr/bin/env bash
# Start Basalt with the tuned RTX 5080 config.
set -euo pipefail
ARCH=${BASALT_ARCH:-$HOME/basalt-v0.11.0-linux-x64}
CONFIG=${BASALT_CONFIG:-$HOME/Project/basalt/basalt_config.rtx5080.json}
cd "$ARCH"
exec .venv/bin/python -m serve.server \
  --engine-bin "$ARCH/bin/basalt" \
  --config "$CONFIG" \
  --debug
```

### 2.3 Build recipe used for the source build

```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
  -DBASALT_MODELS=qwen4exp -DBASALT_PYTHON_ENV=OFF \
  -DCMAKE_CUDA_COMPILER=/usr/local/cuda/bin/nvcc
cmake --build build -j24
```

Builds clean, reports CUDA arch 120 and model `qwen4exp`. Binaries appear in `bin/` at the source
root.

### 2.4 Documentation and evidence added to the branch

| File | Contents |
|---|---|
| `BASELINE.md` | Measured baseline: prefill at 4K/16K/64K, decode by shape, VRAM, RAM, power, and the source-build section |
| `TUNING_LOG.csv` | Every sweep run, one row per run, with tok/s, VRAM, RAM and notes |
| `RESULTS.md` | Full results per sweep, including what did not help and the repeat-run reproducibility section |
| `NOTES.md` | Each change, why it was made, and how to revert it |
| `basalt_config.rtx5080.json` | The tuned config above |
| `run-server.sh` | The start script above |

### 2.5 Commits

| Commit | What it contains |
|---|---|
| `b7ae587af` | Tuned rtx5080 config, run script, sweep log, results (pinned release base) |
| `5bce71b16` | v0.12.0 source build baseline, CUDA 13.1 toolchain, `ple-io ram` re-measured |
| `06dc764e5` | GPU power limit sweep 300/330/360 W |
| `8138f0a92` | Three interleaved trials, `ple-io ram` confirmed, noise floor established |
| `a1a2b15a9` | Speculation window sweep 4/6/10/12, nothing adopted |
| `f76cb8b21` | Eight concurrent slots enabled, 3.36× aggregate decode at 8 chats |
| `8e0e8fe98` | Repeat concurrency A/B twice per arm, result reproduced, cold-start claim corrected |

---

## 3. What was analysed and deliberately not changed

| Candidate | Why it was rejected |
|---|---|
| `kv nvfp4` | Better prefill (+13.8% at 16K, +15.6% at 64K) but carries a documented +0.004-0.008 KLD cost, so it fails the "output unchanged" rule |
| `spec` 4, 6, 10, 12 | `spec 4` regresses structured decode 14.3%; the rest are inside noise |
| GPU power limit 300 or 330 W | No gain over 360 W; prefill moves 2-3% and decode shows no trend |
| `expert-cache` counts, `mmap-experts`, `drafter mtp`, `pool-affinity`, reduced context | Measured neutral or worse |
| fp16 KV instead of int8 | Reported 3-10% slower elsewhere and not better here; int8 kept |
| Fused router, L2 prefetch, 6 lanes, deeper speculation | Reported slower or flat in the field, consistent with our own speculation sweep |

---

## 4. Corrections made during this work

Recorded so the history is not quietly tidied:

1. I claimed `nvcc` and Nsight were missing. Both were installed, just not on `PATH`. Corrected, and
   nothing needed installing.
2. I claimed `ple-io ram` gave +10.1% conversation decode. Three interleaved trials showed that was
   noise; the flag is a prefill win only. Retracted in `RESULTS.md`.
3. I claimed the slow first request after a start was a cost of `max-running: 8`. The repeat run
   showed the one-slot config doing the same thing (140.5 tok/s in one pass, no cold request in the
   other), so it is engine warmup, not the slot count. Corrected in `RESULTS.md` and `NOTES.md`.
4. Exact-text quality comparison, which the brief's rules imply, cannot work on this engine because
   it is not deterministic at temperature 0. Documented in section 1.7 and in `NOTES.md`.

---

## 5. How to revert any of it

| Change | Revert |
|---|---|
| `ple-io: ram` | Delete that line from `basalt_config.rtx5080.json` |
| `max-running: 8` | Delete that line; the engine default is 1 |
| Whole tuned config | Start the server with `~/hermes-context-modes/basalt/basalt_config_qwen_512k.json`, the config that was in service before this work |
| `run-server.sh` | Nothing depends on it; start the server by hand instead |
| Source build | Use the prebuilt `~/basalt-v0.11.0-linux-x64/bin/basalt` as before |

---

## 6. What is still unproven

- Eight simultaneous requests each filling the 524,288-token context. About 1.0 GiB of VRAM headroom
  remains at 8 × 31.5K prompts, so this case needs its own run before being relied on.
- The 20-prompt quality reference from Step 1 does not exist yet, and per section 1.7 it must be
  built as a semantic check rather than saved expected text.
- One end-to-end figure for "original binary and config" against "our binary and config" on the same
  harness has not been measured. The build deltas came from the benchmark tool and the concurrency
  deltas from the API harness, so they must not be multiplied together.
- RAM speed was never established; reading it needs root and privileged access on this host was not
  available. PCIe link is 5.0 x16 as measured.
