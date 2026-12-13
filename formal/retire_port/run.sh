#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
for flags in '' '-D DENSE_TEST';do
echo "retire port flags $flags"
base="read_slang $flags --no-implicit-memories --top step rtl/groq_retire_port.sv formal/retire_port/step.sv; prep -top step -flatten; async2sync; memory_map; opt; check -assert"
yosys -m slang -p "$base; sat -seq 2 -set rst_n 1 -prove-skip 1 -prove bad 0 -verify -show-ports"
# Base case from arbitrary state, with traffic unconstrained through reset.
yosys -m slang -p "$base; sat -seq 2 -set-at 1 rst_n 0 -set-at 2 rst_n 1 -prove-skip 1 -prove reset_dirty 0 -verify -show-ports"
# A solution, not an unsatisfiable query, is required for this cover.
yosys -m slang -p "$base; sat -seq 2 -set rst_n 1 -set-at 1 hit 1 -show-ports" |
  awk '/SAT solving finished - model found/ {hit=1} END{if (!hit) exit 1; print "REACHED: full credit, pop, commit and issue"}'
done
