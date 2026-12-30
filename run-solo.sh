#!/usr/bin/env bash
set -euo pipefail
[[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || { echo "Requires x86-64 Linux" >&2; exit 1; }
here=$(cd -- "$(dirname -- "$0")" && pwd)
cd "${BASALT_ARCH:-$here}"
python=${BASALT_PYTHON:-$HOME/basalt-v0.11.0-linux-x64/.venv/bin/python}
[[ -x $python && -x bin/basalt && -f serve/server.py ]] || { echo "Check BASALT_PYTHON and the source build in $PWD" >&2; exit 1; }
case ${1:-direct} in
    direct) cfg=basalt_config.solo-direct.json ;;
    ram) cfg=basalt_config.solo.json ;;
    *) echo "Usage: $0 [direct|ram]" >&2; exit 2 ;;
esac
exec "$python" -m serve.server --engine-bin "$PWD/bin/basalt" --config "$here/$cfg"
