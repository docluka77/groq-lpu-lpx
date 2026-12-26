#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh one-hot proof directory}")
mkdir "$out"
cd "$REPO"
sha256sum rtl/{groq_pkg,groq_lpu_imem}.sv formal/imem_row_check.sv >"$out/inputs.sha256"
taskset -c "$OR_CPUS" yosys -m slang -p '
  read_slang --single-unit -DSYNTHESIS --top imem_row_check -Irtl rtl/groq_pkg.sv rtl/groq_lpu_imem.sv formal/imem_row_check.sv
  prep -top imem_row_check -flatten
  opt -full
  sat -verify -prove bad 0 -show pc -show bad
' >"$out/proof.log" 2>&1
grep 'SAT proof finished - no model found: SUCCESS' "$out/proof.log"
sha256sum --quiet -c "$out/inputs.sha256"
echo 'IMEM_ROWS_PROVEN slices=8 depth=8' >"$out/result"
