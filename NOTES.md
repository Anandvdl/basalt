# NOTES — rtx5080-qwen4

Every change on this branch, why it exists, and how to revert it.

## Constraints this branch was built under

- No build or profiler access to the target host. The host runs a prebuilt server; there is no shell,
  so `basalt-bench`, `nvidia-smi` and Nsight are unavailable, and no config change can be restarted.
- All numbers recorded so far are API-level, measured from the live server's `timings` object.
  See BASELINE.md for method, scope and what remains unmeasured.
- Nothing here claims a speedup. No code change has been made yet.

## Changes

### 1. Pin to release tag v0.12.0, branch `rtx5080-qwen4`
Why: the brief requires a release pin and no automatic tracking of upstream main. Docs on `main`
describe features that postdate releases, so all documentation checks were made at the tag.
Revert: `git checkout main` (or delete the branch); no files changed.

### 2. Add BASELINE.md
Why: record the measured starting point before any change, with the environment read from the running
server rather than assumed. Docs only; no runtime effect.
Revert: `git revert <sha>` or delete the file.

## Discrepancies found against the brief

- `bin/basalt-probe` does not exist at v0.12.0. It was removed in v0.8.0
  (`docs/changelog/0.8.0.md`, `0.7.3.md`). Step 1 cannot run it; `basalt-bench` plus the engine's
  start-up link probes replace it.
- `CMAKE_CUDA_ARCHITECTURES=120` is already the default on x86-64, and CMakeLists.txt states the main
  kernels compile for sm_120 only. Step 3.2 is a no-op as written.
- The Qwen4-35B-A3B docs record that changing which experts fit in VRAM changes generated text,
  because CPU and GPU round differently. A strict "output must match the reference" rule will
  therefore reject legitimate placement changes; the documented gate is KLD (`--quality`, `--kld`),
  with `--adapt-swaps 0` when comparing placements.
- Serving is currently single-slot (`total_slots: 1`), so the 1-8 concurrent chat target is being
  serialised. Fixing that is a start-up setting (`--max-running`), not a code change.

## Host findings (after SSH access, 2026-12-30)

The target turned out to differ from the brief in ways that constrain the plan:

1. The live server is the prebuilt **v0.11.0** archive (`~/basalt-v0.11.0-linux-x64`, build
   `14a54d7236`), started as user `prem` with config
   `~/hermes-context-modes/basalt/basalt_config_qwen_512k.json` (`kv: int8`, `max-context: 524288`).
   It is not v0.12.0, and not the `~/Project/basalt` source, which sits at `v0.8.0-52` on `main`.
   Consequence: this baseline describes v0.11.0. The pinned v0.12.0 branch cannot run here yet.
2. **`nvcc` is not installed**, so no source build is possible. Note: cmake 4.2.3 and gcc 15.2.0 are
   present and new enough; the CUDA toolkit is the only missing piece. This blocks all of Step 3 and
   any measurement of this branch's own binaries.
3. No passwordless `sudo`. Power-limit sweeps (`nvidia-smi -pl`) and anything root-owned are blocked.
   Everything else needed so far worked as user `prem`.
4. The CPU has **no AVX-512** (Core Ultra 9 285K), and the engine warns that expert kernels fall back
   to AVX-2. Since offloaded experts run on the CPU, this is a plausible decode bottleneck to profile,
   not something to assume.
5. The server is not managed by systemd; it is a plain user process. It can be stopped and restarted
   without root, but it is a live service, so benchmark runs interrupt it. Always restart it with the
   exact command recorded in BASELINE.md.

## Step 2 config tuning (no source change)

All measured; see TUNING_LOG.csv and RESULTS.md. Two files added, no code touched.

### 3. Add `basalt_config.rtx5080.json`
Why: ships the best quality-preserving config found by the sweep. It is the previous live config
(`kv: int8`, `max-context: 524288`, `gpu: 0`) plus `"ple-io": "ram"`, which measured +10.1%
conversation decode with prefill unchanged within noise and no quantization change.
Validated by actually serving with it: engine logged `kv=int8 ctx=524288 ple-io=ram`, locked the
10.7 GiB n-gram table in RAM, loaded in 6.6 s, and served a request.
Revert: point the server back at `~/hermes-context-modes/basalt/basalt_config_qwen_512k.json`, or
delete the `"ple-io": "ram"` line.

### 4. Add `run-server.sh`
Why: one command starts the server with the tuned config. Uses the same v0.11.0 archive and Python
entry point already in service, so nothing else changes.
Revert: stop the server and start it with the original config path instead; no files depend on it.

### 5. Set `max-running: 8` in `basalt_config.rtx5080.json`
Why: with the shipped slot count of one, concurrent chats simply queued. Aggregate decode
throughput was flat at 300-346 tok/s whether one or eight chats were open, and per-stream speed at
eight chats fell to 50 tok/s. With eight slots, eight concurrent chats reach 1,008 tok/s aggregate
(3.36x) at 130 tok/s per stream, single-stream is unchanged within noise, and no request OOMs in
any measured configuration up to eight concurrent 31.5K-token prompts. Measurements and the VRAM
table are in RESULTS.md.
Caveat: the first request after a server start is slow, 118-141 tok/s against 340-390 warm. That is
engine warmup and not caused by the slot count: the one-slot config showed it in one of two repeat
passes (140.5 tok/s) and not the other (351.6 tok/s). Eight simultaneous requests each filling the
524,288-token context were not tested and are the remaining OOM risk.
Revert: delete the `"max-running": 8` line from `basalt_config.rtx5080.json`, or start the server
with a config that omits it; the engine default of 1 is the pre-change behaviour. No code depends
on the value.

### Quality comparison method had to change
The rule to compare every change against the Step 1 quality reference assumed deterministic output.
This engine is not deterministic at temperature 0: two runs of the identical config produced
different prose, with three-word-shingle similarity 0.543 between them and 0.022 on one prompt, while
deterministic prompts (a list, a JSON object) came back byte-identical. Any quality gate for this
project has to compare facts and structure rather than exact strings, otherwise it flags the
baseline against itself. Details in RESULTS.md.

### Deliberately not applied
- `kv nvfp4`: measured better prefill (+13.8% at 16K, +15.6% at 64K) but carries a documented
  +0.004-0.008 KLD cost, so it fails the "output unchanged" rule. Left as a one-line opt-in.
- `expert-cache` counts, `mmap-experts`, `drafter mtp`, `pool-affinity`, reduced context: all measured
  neutral or worse. Recorded in RESULTS.md rather than adopted.
- ~~`max-running` for concurrency~~: since measured and adopted, see change 5 above.
