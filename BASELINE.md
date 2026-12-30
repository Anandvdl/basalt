# BASELINE — Qwen4-35B-A3B (qwen4) on the OMEN RTX 5080

Measured, not estimated. Two independent methods: `basalt-bench` on the host, and the live
server's own `timings` over the OpenAI API. No source change was made to produce these numbers.

## Environment (measured on the host)

| Item | Value | How |
|---|---|---|
| GPU | NVIDIA GeForce RTX 5080, 16,303 MiB | `nvidia-smi` |
| Driver | 595.112.07 | `nvidia-smi` |
| Power limit / peak draw | 360 W cap, **360.58 W peak** during bench | `nvidia-smi`, sampled 2 s |
| PCIe | **5.0 x16**, host-to-device 49.0 GB/s | `basalt-bench --hardware` |
| RAM | 61 GiB total, **82.3 GB/s read** | `free -h`, `basalt-bench --hardware` |
| CPU | Intel Core Ultra 9 285K, 24 cores, 1 thread/core, 5.7 GHz max | `lscpu` |
| CPU ISA note | **no AVX-512** — engine warns expert kernels run on AVX-2 | engine log |
| Disk | 1.7 TB NVMe, 923 GB free | `df -h` |
| Model | `Qwen4-35B-A3B-NVFP4.basalt`, 33 GB on disk, 31.1 GiB loaded | engine log |
| Build | **v0.11.0 (14a54d7236)**, prebuilt archive | `basalt --version` |
| Serving config | `kv: int8`, `max-context: 524288`, `gpu: 0`, slots 1 | running process |

Two facts that matter for everything after this:

1. The live server is the prebuilt **v0.11.0** archive at `~/basalt-v0.11.0-linux-x64`, launched as
   user `prem` (not systemd), config `~/hermes-context-modes/basalt/basalt_config_qwen_512k.json`.
   It is **not** v0.12.0, and not the `~/Project/basalt` source (that checkout is `v0.8.0-52` on `main`).
2. `nvcc` is not installed, so no source build is possible on this host yet. See NOTES.md.

## Prefill and decode (`basalt-bench`, 3 reps, engine tokens/s)

Command: `basalt-bench --model .../Qwen4-35B-A3B-NVFP4.basalt -p 4096,16384,65536 -t conv,struct,prose
-r 3 --kv int8 --max-context 524288 --gpu 0`, server stopped so the GPU was exclusive.

| Test | tok/s (mean ± sd) | Notes |
|---|---:|---|
| pp4096 | 18,134 ± 4,707 | first rep cold (12,700); warm reps 20,748 and 20,955 |
| pp16384 | 22,000 ± 1,355 | |
| pp65536 | 21,236 ± 59 | very stable |
| tg conv | **396 ± 15** | accept 58.3%, draft len 2.72 |
| tg struct | **906 ± 6** | accept 93.1%, draft len 6.91 |
| tg prose | **351 ± 12** | accept 54.0%, draft len 2.19 |

Peak **VRAM 15,233 MiB** of 16,303, peak power **360.58 W** at the 360 W cap. Wall-clock prefill is
lower than engine rate on the short depth (11,677-18,419 wall vs 20,955 engine at 4K), i.e. fixed
per-request overhead is material at 4K and negligible by 16K.

Reading: structured output is the strong case (906 tok/s) because drafting accepts 93% of tokens at
7-token drafts. Conversation and prose accept only 54-58% at ~2.2-2.7 tokens, so they sit near
350-400 tok/s. Decode speed is therefore dominated by draft acceptance, which is the clearest lever
for the decode goal.

## Cross-check over the API (independent method)

Live server, greedy, reasoning off, unique prompts (cache_n = 0), median of 3:

| Context | Prefill tok/s | Decode tok/s |
|---|---:|---:|
| ~3.9K | 14,674 | 363 |
| ~15.7K | 16,273 | 370 |
| ~62.6K | 16,079 | 279 |

Decode agrees with `basalt-bench` conversation (363-370 vs 396). Prefill reads lower here because
these are full request round-trips through the Python server with different prompt content, whereas
`basalt-bench` reports engine-internal rate. Both are real; they measure different boundaries.
Decode at 64K falls ~23% versus 4-16K, the first context-related cost to be seen.

## Concurrency

`total_slots: 1` on the live server. With 8 simultaneous requests, per-request decode held near
370 tok/s while wall time grew to 4.3 s, the signature of queueing rather than parallel batching.
Aggregate throughput stayed flat (~310-375 tok/s). The 1-8 concurrent chat goal is therefore not
currently served concurrently; enabling it is a start-up setting (`--max-running`), not a code change.

## Not measured, and why

- Power/clock sweeps (300/330/360 W): `nvidia-smi -pl` needs root; `sudo` requires a password here.
- Anything on v0.12.0 or on modified source: `nvcc` is absent, so nothing builds.
- Nsight Systems / Nsight Compute profiles: not installed on the host.
- Quality reference sample: not yet captured; needed before the first code change.
- 4K/16K/64K at 8 concurrent chats: blocked by the single slot.

## Reproduce

```sh
ARCH=~/basalt-v0.11.0-linux-x64
MODEL=~/Project/basalt/models/Qwen4-35B-A3B-NVFP4.basalt
$ARCH/bin/basalt-bench --model "$MODEL" -p 4096,16384,65536 -t conv,struct,prose -r 3 \
  --kv int8 --max-context 524288 --gpu 0        # stop the server first: it needs the whole GPU
```

## Source build v0.12.0 — the real Step 1/3 reference

Everything above was measured on the prebuilt **v0.11.0** archive, because no compiler was
available then. That is now fixed: the CUDA toolkit was already installed at `/usr/local/cuda`
(CUDA **13.1.115**), just not on the non-interactive `PATH`. Nothing needed installing.

The branch `rtx5080-qwen4` builds from source at tag v0.12.0:

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DBASALT_MODELS=qwen4exp \
  -DBASALT_PYTHON_ENV=OFF -DCMAKE_CUDA_COMPILER=/usr/local/cuda/bin/nvcc
cmake --build build -j24          # ninja present; ~2 min wall on 24 cores
./bin/basalt --version            # v0.12.0 (b7ae587af1)
```

Configure reports `CUDA arch 120` and `models qwen4exp`; the build is clean with no errors.
The main binaries land in `bin/` at the source root, not in `build/`.

Same command and flags as the v0.11.0 baseline, so the columns are comparable:

| Test | v0.11.0 default | v0.12.0 default | v0.12.0 `ple-io ram` |
|---|---:|---:|---:|
| pp4096 | 18,134 | 19,097 (+5.3%) | **21,717 (+19.8%)** |
| pp16384 | 22,000 | 22,724 (+3.3%) | **23,891 (+8.6%)** |
| pp65536 | 21,236 | 22,127 (+4.2%) | 22,088 (+4.0%) |
| tg conv | 396 | **436 (+10.2%)** | 439 (+10.9%) |
| tg struct | 906 | **947 (+4.5%)** | 938 (+3.5%) |
| tg prose | 351 | 343 (-2.4%) | 359 (+2.3%) |

Reading, stated carefully:

- v0.12.0 from source is already faster than v0.11.0 on the same flags. Two things changed at
  once (engine version, and toolchain: the prebuilt used CUDA 13.0.88, this build 13.1.115), so
  this table does not attribute the gain to either one alone.
- `ple-io ram` reproduces on v0.12.0 as a **prefill** win (+13.7% at 4K, +5.1% at 16K over
  v0.12.0 default). Its decode effect did not reproduce: conv +0.6%, struct -0.9%, prose +4.9%
  are inside the run-to-run noise seen earlier. The +10.1% conv attributed to it in RESULTS.md was
  a v0.11.0 measurement and should not be carried over.
- Decode remains draft-acceptance bound, as in the v0.11.0 baseline.

One pitfall worth recording, found in source rather than docs: `basalt-bench --set` passes the
flag string verbatim (`set_arg` in `src/program/engine_session.cpp` adds no dashes), so it must be
`--set "--ple-io ram"`. `--set "ple-io ram"` makes the engine exit with
`unknown argument: ple-io`, which reads like a missing feature but is not one.
