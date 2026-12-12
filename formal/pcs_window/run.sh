#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
base="read_slang --top check -Irtl rtl/groq_c2c_serdes_pcs.sv formal/pcs_window/check.sv; prep -top check -flatten; async2sync; memory_map; opt; check -assert"
sat="sat -seq 13 -set-at 1 rst_n 0 -set rst_n 1 -show-ports"
yosys -m slang -p "$base; $sat -verify -prove bad 0; $sat -falsify -prove hit 0"
echo 'Prove universal transition from arbitrary state'
yosys -m slang -p "read_slang --top step -Irtl rtl/groq_c2c_serdes_pcs.sv formal/pcs_window/step.sv; prep -top step -flatten; async2sync; memory_map; opt; check -assert; sat -seq 2 -set rst_n 1 -prove-skip 1 -prove bad 0 -verify -show-ports"
