# RESULTS — config tuning on the RTX 5080

Scope: startup settings only (no source change). Baseline is the Step 1 instrumented run, same
`basalt-bench` shape, `-r 3`. Candidates were identified by a 13-variant single-repetition sweep, then
re-measured at `-r 3` before being claimed. All numbers are engine tok/s from `basalt-bench`.
Quality: every setting below is quality-neutral except `kv nvfp4`, which is flagged.

## Before / after (3 reps, 4k+16k+64k prefill, conv/struct/prose decode)

| Setting | pp4096 | pp16384 | pp65536 | conv | struct | prose |
|---|---:|---:|---:|---:|---:|---:|
| Baseline `kv int8` | 18,134 | 22,000 | 21,236 | 396 | 906 | 351 |
| `ple-io ram` | 20,714 (+14.2%) | 22,802 (+3.6%) | 21,126 (-0.5%) | **436 (+10.1%)** | 914 (+0.9%) | 352 (+0.3%) |
| `kv nvfp4` | 18,482 (+1.9%) | 24,051 (+9.3%) | **24,579 (+15.7%)** | 416 (+5.1%) | 914 (+0.9%) | 345 (-1.7%) |
| `kv nvfp4` + `ple-io ram` | **21,346 (+17.7%)** | **25,039 (+13.8%)** | **24,540 (+15.6%)** | 427 (+7.8%) | 907 (+0.1%) | 338 (-3.7%) |

Read this conservatively. The 4K prefill baseline carried a large spread (18,134 ± 4,707, cold first
rep), so its percentage is the least trustworthy cell in the table; the 16K and 64K prefill gains are
the solid ones. Decode standard deviation was roughly ±12-15 tok/s, so the prose changes (-1.7%,
-3.7%) are inside noise and should not be read as regressions, and the `ple-io ram` conversation gain
(+40 tok/s) is the one clear decode win.

## Recommendation

Two defensible configs, because they differ in quality risk:

- **Quality-preserving: `kv int8` + `ple-io ram`.** Conversation decode +10.1%, struct flat, prose
  flat, prefill unchanged within noise. No quantization change, so output is unaffected. Costs
  10.73 GiB of RAM to lock the n-gram table (61 GiB installed, ~34 GiB available, fits).
- **Speed-first: `kv nvfp4` + `ple-io ram`.** Best prefill overall (+13.8% at 16K, +15.6% at 64K) and
  conversation +7.8%. But NVFP4 KV costs roughly +0.004 to +0.008 KLD against int8 per the model's
  own precision documentation, so it is a small but real quality change and does not meet a strict
  "output unchanged" bar.

`basalt_config.rtx5080.json` ships the quality-preserving one. The speed-first variant is one line.

## What did not help

- **Capping the expert cache** is catastrophic, not a tuning knob. `expert-cache 128` cut VRAM to
  5,115 MiB and collapsed prefill to ~4,000 tok/s and conversation decode to 118 tok/s. `384` was
  worse still (~1,500 tok/s). The automatic plan (6,939 slots, 11,711 MiB) is far better than any
  hand-picked smaller number. Leave `expert-cache` at `auto`.
- **`mmap-experts`** regressed decode (284 vs 404 conv) and 64K prefill (18,162 vs 21,256). The RAM
  copy is faster here; do not switch to a file mapping.
- **Turning speculation off** (`spec 0`) halved conversation decode (211 vs 404) and cut structured
  output by four times (219 vs 901). Drafting is the single largest decode factor measured, so it
  stays on.
- **`drafter mtp`** raised acceptance (65.4% conv, 59.1% prose) but lost on structured output
  (820 vs 901) against the default DFlash 2. Keep the default.
- **`drafter dmtp`** is not available: the engine refuses it because this pack has no `dmtp` section.
- **CPU affinity** barely matters: `p-cores` (7 pool workers) 426 conv vs `all` (23 workers) 428,
  and zero acceptance change. Not worth pinning.
- **Reducing context to 131072** gave no reliable gain (conv 441 vs 404 at one rep, but 64K prefill and
  touches nothing), so shrinking context is not a free win.
- **`kv fp16`** was slower than int8 on every metric (378 conv, 830 struct) and uses more memory.

## Caveats

- Single-repetition sweep rows are cold-contaminated on prefill; only the `-r 3` rows support claims.
- All runs are on v0.11.0 (build 14a54d7236). v0.12.0 could not be built: no `nvcc` on the host.
- Power was pinned at the 360 W cap throughout (peak 360.58 W), so no power headroom was available to
  trade; a lower `-pl` sweep needs root.
- No quality reference sample was captured, so the nvfp4 KLD cost is quoted from the model's
  documentation, not measured here.

## Regression: repeated trials on the v0.12.0 source build

Purpose: turn the earlier single measurements into a baseline whose noise is known, so future
changes can be judged against it instead of against run-to-run wobble. Three trials per variant,
each trial itself 3 reps, and the two variants interleaved within every trial so thermal drift
cannot systematically favour one. GPU exclusive, server stopped, power sampled every 2 s; peaks
were 356-363 W across all six runs, i.e. every run sat at the 360 W cap as intended.

| Test | default | ple-io ram | delta |
|---|---:|---:|---:|
| pp4096 | 19,025 ± 195 | **21,957 ± 80** | **+15.4%** |
| pp16384 | 22,631 ± 22 | **23,815 ± 29** | **+5.2%** |
| pp65536 | 22,029 ± 74 | 21,979 ± 48 | -0.2% |
| tg conv | 431 ± 14 | 435 ± 13 | +1.0% |
| tg struct | 933 ± 1 | 933 ± 1 | 0.0% |
| tg prose | 346 ± 9 | 350 ± 3 | +1.2% |

Mean ± sd across the three trials.

What this establishes:

- `ple-io ram` is a real prefill win, not noise. The 4K delta is 15.4% against a standard
  deviation of 1.0% on the default side; the 16K delta is 5.2% against 0.1%. Both are many
  standard deviations wide, so the effect is solid.
- The same flag does nothing at 64K (-0.2%) and nothing for decode (+1.0%, 0.0%, +1.2%, all
  inside noise). The v0.11.0 result that credited it with +10.1% decode was noise; that claim
  is retracted here.
- Noise floor per test, which is what future changes must beat: pp16384 is the most reproducible
  (0.1%), pp65536 0.3%, pp4096 1.0%, struct 0.1%, prose 2.6%, and conv 3.2% is the noisiest.
  A change to conversation decode therefore needs a double-digit gain to be believable, while a
  change to structured decode can be resolved at ~1%.
- Conversation decode variance tracks draft acceptance, which moved 59.7/62.6/60.6% across the
  three default trials while tok/s moved 423/447/421 with it. Variance here is prompt-driven
  acceptance, not thermal or power. This is why decode claims need repeated trials.
- Caveat on the 4K row: the first rep at 4K runs cold, which is why the default side carries
  1% sd there. Part of the `ple-io ram` advantage at 4K is avoiding that cold cost, since it
  locks the n-gram table in RAM at start. That is still a real benefit to a user, who feels the
  first request, but it should be described as first-request latency rather than steady state.

## Speculation window sweep — negative result, nothing adopted

Decode is acceptance-bound, so the obvious lever was the verify window. Tested properly:
decode-only, 5 reps per run, two interleaved trials per window, ten conditions plus a smoke check
that `--spec 12` is accepted (it is).

| Test | default | spec 4 | spec 6 | spec 10 | spec 12 |
|---|---:|---:|---:|---:|---:|
| tg conv | 416 | 411 (-1.1%) | 405 (-2.5%) | **437 (+5.1%)** | 425 (+2.2%) |
| tg struct | 930 | **797 (-14.3%)** | 931 (+0.1%) | 931 (+0.1%) | 935 (+0.6%) |
| tg prose | 340 | 344 (+1.2%) | 339 (-0.5%) | **350 (+2.8%)** | 347 (+2.0%) |

Mean tok/s. Deltas are against the default window.

Reading:

- No window is worth adopting. `spec 10` looks best on the surface, but its conversation gain
  (437 against 416) is inside the 10.5 tok/s trial-to-trial spread measured on the default side,
  and its prose gain of 2.8% is small. That is not a change worth making on this evidence.
- Windows 6, 10 and 12 all sit within about 1% of default on structured decode, so the shipped
  default is already near-optimal for the strongest test.
- `spec 4` is a genuine, reproducible regression: structured decode falls 14.3% to 797 tok/s,
  with a trial spread of 0.1. The instructive part is that acceptance there rose to 96.7-97.0%,
  higher than any other window, and it was still much slower. Acceptance rate alone does not
  predict decode speed, because a shorter window carries fewer tokens per verification. Any
  future tuning aimed at acceptance has to hold window size fixed to mean anything.
- Decode-only runs peaked at 262-269 W against the 360 W cap. That is direct evidence for the
  hypothesis raised in the power-limit sweep: decode is nowhere near the power ceiling, so
  decode work should target the drafting and verification path, not GPU power or bandwidth.
- Config unchanged. `basalt_config.rtx5080.json` still ships the default speculation window.
