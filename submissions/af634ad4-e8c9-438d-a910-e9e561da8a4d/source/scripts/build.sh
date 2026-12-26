#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
python3 "${SKILL_DIR:-../../../sdk}/phk.py" pack native build/KeepAwake.phk
