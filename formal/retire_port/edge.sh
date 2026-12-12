#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
# First edge establishes an empty boundary. The next edge samples arbitrary
# injectors. On the third sample check the exact first-hop data and valid.
yosys -m slang -p "read_slang --top edge_check -Irtl --single-unit rtl/groq_stream_fabric.sv formal/retire_port/edge.sv; prep -top edge_check -flatten; async2sync; opt; check -assert; sat -seq 3 -set rst_n 1 -prove-skip 2 -prove bad 0 -verify -show bad"
