#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
yosys -m slang -p 'read_slang --no-implicit-memories --top switch_step -Irtl rtl/groq_dragonfly_8chip_cluster.sv formal/pcs_window/switch_step.sv; prep -top switch_step -flatten; async2sync; memory_map; opt; check -assert; sat -seq 2 -set rst_n 1 -prove-skip 1 -prove bad 0 -verify -show-ports'
