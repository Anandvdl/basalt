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

### Deliberately not applied
- `kv nvfp4`: measured better prefill (+13.8% at 16K, +15.6% at 64K) but carries a documented
  +0.004-0.008 KLD cost, so it fails the "output unchanged" rule. Left as a one-line opt-in.
- `expert-cache` counts, `mmap-experts`, `drafter mtp`, `pool-affinity`, reduced context: all measured
  neutral or worse. Recorded in RESULTS.md rather than adopted.
- `max-running` for concurrency: the single-slot serialisation finding needs its own measured run
  before it is changed, and that was not done here. Do not set it blind.
