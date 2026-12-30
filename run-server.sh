#!/usr/bin/env bash
# Start Basalt with the tuned RTX 5080 config.
# Tuned setting vs the previous live config: "ple-io": "ram" (measured +10.1% conversation
# decode, prefill unchanged). Everything else matches the config that was already serving.
set -euo pipefail
ARCH=${BASALT_ARCH:-$HOME/basalt-v0.11.0-linux-x64}
CONFIG=${BASALT_CONFIG:-$HOME/Project/basalt/basalt_config.rtx5080.json}
cd "$ARCH"
exec .venv/bin/python -m serve.server \
  --engine-bin "$ARCH/bin/basalt" \
  --config "$CONFIG" \
  --debug
