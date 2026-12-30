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
