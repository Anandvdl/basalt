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

## Concurrency: `max-running` 1 -> 8 — the largest measured win

Everything above measures one request at a time. The brief is a single user with 1-8 concurrent
chats, so the server's slot count matters more than any kernel tweak. Baseline server behaviour
was one in-flight request: extra chats queued and ran one after another.

Harness: `conc_bench.py` through the OpenAI-compatible API, 256-token outputs, temperature 0, a
unique nonce per request to defeat prompt caching, three waves per concurrency level. Aggregate
throughput is total completion tokens divided by wall time for the whole level.

| Concurrent chats | slots=1 aggregate tok/s | max-running=8 aggregate tok/s | Change | slots=1 per-stream | max-running=8 per-stream |
|---|---:|---:|---:|---:|---:|
| 1 | 338 | 320 | -5% (inside noise) | 338 | 320 |
| 2 | 346 | **466** | +35% | 206 | 235 |
| 4 | 300 | **702** | +134% | 96 | 181 |
| 8 | 300 | **1,008** | +236% | 50 | 130 |

Means of three waves. Zero HTTP errors at every level in both arms.

Reading:

- With one slot, aggregate throughput is flat at roughly 300-346 tok/s no matter how many chats
  are open, while per-stream speed collapses from 338 to 50 tok/s. That is textbook
  serialisation: the queue absorbs the load and the user sees each answer get 6.7x slower.
- With eight slots, aggregate throughput scales to 1,008 tok/s at eight chats, 3.36x the single
  slot baseline, and per-stream speed at eight chats is 130 tok/s instead of 50. Not a single
  request is faster; the machine simply stops idling between tokens.
- Single-stream performance is unchanged within harness noise: 320 against 338 tok/s at level 1,
  where the trial spread on both sides is about 10-30 tok/s. A dedicated six-wave single-stream
  check gave 343 tok/s on the original config against 335 steady-state with eight slots, a 2-3%
  gap that is not separable from noise here.
- Correction, added after the repeat run below: the first request after a server start is slow, but
  it is not caused by the slot count. The original one-slot config showed the same cold first
  request (140.5 tok/s) in one of its two runs, and no cold request at all (351.6 tok/s) in the
  other. That is engine warmup, not a cost of eight slots.

### Zero-OOM check under real prompt length

Sixteen-token prompts would not prove anything about VRAM, so the same arm was pushed with long
prompts and VRAM sampled once per second during the run.

| Load | Result | Peak VRAM | Peak RAM |
|---|---|---:|---:|
| 1 request, 31.5K prompt | 1/1 ok | 15,185 MiB | 29 GiB |
| 8 concurrent, 6.4K prompts | 8/8 ok | 15,233 MiB | 29 GiB |
| 8 concurrent, 31.5K prompts | 8/8 ok, 17,901 tok/s aggregate prefill | 15,203 MiB | 29 GiB |

Peak VRAM at eight concurrent 31.5K-token requests is within 50 MiB of a single request of the
same length, which says the KV pool is preallocated rather than growing per slot. Eight slots did
not buy VRAM pressure in any measured configuration. Untested and therefore still unproven: eight
simultaneous requests that each actually fill the 524,288-token context. The 15.2 GiB figure leaves
about 1.0 GiB of headroom on a 16,303 MiB card, so that case deserves its own run before anyone
relies on it.

### Quality check, and a correction to the method

The rule says to compare output against the Step 1 quality reference after every change. Four
fixed prompts at temperature 0, 128 tokens, run on both configs. Two of the four, a prime list and
a JSON object request, came back byte-identical. The two free-form prose prompts did not, so the
same binary baseline config was run twice and compared with itself: it also differed, with a mean
three-word-shingle similarity of 0.543 between its own two runs, and 0.022 on one prompt.

This engine is not deterministic at temperature 0. Run-to-run paraphrase variation is as large as
the variation between the two configs (0.678 and 0.513 for the eight-slot config against the two
baseline runs). Consequences, stated plainly:

- Exact-text comparison cannot validate a change on this engine, so the Step 1 reference has to be
  checked semantically, fact against fact, not by diffing strings. An exact-match gate would reject
  identical configs.
- Nothing in this comparison suggests the eight-slot config degrades quality. Deterministic prompts
  are identical, and the prose differences are ordinary paraphrase with the same facts in them.
- `max-running: 8` is therefore adopted into `basalt_config.rtx5080.json`.

## Repeat run: does the concurrency result reproduce?

The concurrency numbers above came from one pass per arm. Repeated the whole thing a second time
on the same engine binary and the same two configs, two passes per arm, alternating arms so thermal
drift could not favour either side. Each pass is three waves through the same API harness.

Aggregate decode tok/s, all six waves per level pooled across the two passes:

| Chats | slots=1, mean (sd) | max-running=8, mean (sd) | Ratio |
|---|---:|---:|---:|
| 1 | 317.4 (88.5) | 267.9 (114.2) | see below |
| 2 | 335.2 (19.8) | **476.1** (29.0) | 1.42x |
| 4 | 298.7 (2.6) | **692.0** (24.9) | 2.32x |
| 8 | 298.6 (8.5) | **1,009.5** (20.2) | **3.38x** |

Per-stream at eight chats: 49.8 and 50.8 tok/s on the one-slot config in the two passes, 131.1 and
131.6 with eight slots. Every level reproduced inside a few percent of the first measurement, and
the 3.38x at eight chats matches the 3.36x first reported. The effect is real and stable.

The level 1 row needs reading carefully, because its spread is huge and the reason is the cold first
request. First-request throughput in the four passes: 351.6 (slots=1), 140.5 (slots=1), 122.9
(max-running=8), 118.7 (max-running=8). A cold start therefore appears on both configs, so it is
engine warmup rather than a property of the slot count, and the earlier attribution of it to eight
slots was wrong. Discarding the first wave of each pass, single-stream decode is 353.1 tok/s on the
one-slot config against 341.5 with eight slots, a 3.3% gap with spreads of 23.2 and 9.6. That is
consistent with the 2-3% seen in the dedicated six-wave check: eight slots probably cost single
stream throughput in the low single digits, which is well under the 2.6x per-stream gain at eight
concurrent chats. Anyone comparing single-stream numbers on this engine must discard the first
request after a start or the result is meaningless.
