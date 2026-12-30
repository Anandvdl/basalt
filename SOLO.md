# Linux single-session profile

One model, one GPU, one active request. Other requests queue. This branch keeps
the previous eight-slot profile intact. No changes to CUDA, sampling, model
weights, KV precision, context length, speculation or power limit.

## Launch

Use the existing Linux source checkout with the matching v0.12.0 build.
Stop the previous service first; the two instances cannot share this GPU.
Run only on a trusted LAN: these profiles retain the original LAN binding
without authentication. Debug logging is off.

```bash
export BASALT_ARCH="$HOME/basalt-5080"
./run-solo.sh direct
# Alternatively, instead of the above:
# ./run-solo.sh ram
```

The Python interpreter defaults to the existing virtual environment in the
older distribution. The server module and engine both come from BASALT_ARCH,
not from that distribution. Set BASALT_PYTHON to another compatible interpreter
if needed. When building this branch from scratch in its own checkout, unset
BASALT_ARCH and use:

```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
  -DBASALT_MODELS=qwen4exp -DBASALT_PYTHON_ENV=OFF \
  -DCMAKE_CUDA_COMPILER=/usr/local/cuda/bin/nvcc
cmake --build build -j24
./run-solo.sh
```

## Cache policy

- Direct reads the n-gram table from NVMe on demand, with the normal row
  cache. RAM locks that table in memory. This is separate from expert placement.
- The solo chain keeps two checkpoints (root and latest) rather than six.
  The engine also reserves slot and save buffers. See
  [pool sizing](include/basalt/program/conv_cache.hpp).
- A parking minimum of 524289 exceeds the 524288 context ceiling. This skips
  the [outgoing snapshot](src/program/serve/session_write.cpp) and suppresses
  [spare segment preparation](src/program/serve/runtime.cpp) for that chat.
  A zero RAM cache budget alone does not prevent this snapshot.
- Send the full message history. Returning to another chat or editing an old
  turn can require recomputation. Do not use this profile if alternating chats
  or relying on parked state. Revisit the parking minimum if raising context.
- To undo just the cache policy remove prompt-cache and conversation-cache-min-tokens.
  To roll back fully, stop this launcher and restart the previous service with
  its original binary and config. No existing service files are replaced.

## Measurements, 2026-12-30

Ubuntu x86-64, RTX 5080 at 360 W, Qwen4-35B-A3B NVFP4, int8 KV, context
524288, one request at a time. [Run-level data](SOLO_RUNS.csv) in order.
Choose direct for lower memory. RAM remains an option for prefill-heavy use.

| Profile | Loaded GiB | After switch GiB | Warm API tok/s | Long ms | Follow-up ms | Switch ms |
|---|---:|---:|---:|---:|---:|---:|
| O: previous service, v0.11.0 | 21.66 | 22.13 | 317.4 | 1439 | 48.8 | 174.6 |
| A: source RAM control | 32.24 | 32.59 | 342.2 | 1384 | 43.5 | 145.4 |
| B: source RAM solo | 31.99 | 32.00 | 345.9 | 1380 | 42.9 | 72.0 |
| C: source direct control | 21.57 | 21.90 | 347.5 | 1390 | 46.2 | 150.3 |
| D: source direct solo | 21.32 | 21.37 | 349.1 | 1391 | 46.2 | 77.3 |

The C/D comparison saves about 251 MiB at load and 546 MiB after switching,
with no convincing steady decode gain (mean server generation 370.0 vs
368.6 tok/s). Locked checkpoint pool: 632 to 379 MiB. Sampled GPU memory
after the long request was 15185 MiB across runs, not a peak measurement.
The major RAM difference between B and D is the n-gram table, not slots.
The faster switch trades away a ready-to-restore copy of the previous chat.

### Protocol and limitations

O1, A1, B1, B2, A2, O2, C1, D1, D2, C2. O was measured before each block
with the old binary, its server and debug enabled. It is an operational
reference, not a controlled estimate of the cache effect. A-D all used the
same v0.12.0 build b7ae587af (identical engine and server source to 0d252a77c),
binary SHA256 f393117f1ac51e409b253f622fe270c5df9efbd62ababafc0098dbc73b3d0133.
Candidate settings: 7af7f57bc. A and C used the corresponding candidate JSON
without the two cache keys, launched with the same Python module and binary.
GPU expert counts were auto-selected, not pinned: 6932 in A/B, 6945 in C/D,
6939 in O. Adaptive swaps remained enabled. Compare within each block.

Each run used local non-streaming POST /v1/chat/completions, temperature 0,
reasoning_effort none, max_tokens 256. Requests 0 through 6 used the decimal
index followed by ": Explain the thermodynamics of an espresso machine in great detail."
Exclude request 0 from warm throughput. Divide 3072 output tokens by combined
wall seconds over the two sets of six. Server generation rates are separate
log values, not API throughput; unavailable values are blank. Memory is summed
Linux smaps_rollup PSS of the server and direct children, not whole-system RAM.

Next: "Remember the code BLUE79. " plus "The river flows past the hill. "
4500 times plus "What was the code? Reply with the code alone." (31541 input
tokens). Append the answer and "Repeat that code again. Nothing else." Then
start a new chat with "What is 17 times 23? Reply with only the number."
All ten runs returned BLUE79 twice and 391; all follow-ups reused 31544 tokens.
Times include the entire response. This repetitive prompt is not a general
prefill benchmark. No full-context stress test, broad quality gate or kernel
speedup claim. Only two runs per profile.
