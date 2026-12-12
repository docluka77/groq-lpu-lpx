#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
base="read_slang --no-implicit-memories --top ontime -Irtl rtl/groq_nim_realsync.sv formal/pcs_window/ontime.sv; prep -top ontime -flatten; async2sync; memory_map; opt; check -assert"
sat="sat -seq 2 -set rst_n 1 -show-ports"
yosys -m slang -p "$base; $sat -prove-skip 1 -prove bad 0 -verify; $sat -falsify -prove hit 0"
