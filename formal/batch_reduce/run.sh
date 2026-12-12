#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=${1:?Pass a new proof directory}
mkdir -- "$out"
out=$(realpath -- "$out")
yosys -m slang -p "read_slang --top check rtl/groq_head_reduce.sv formal/batch_reduce/check.sv; prep -top check -flatten; async2sync; memory_map; opt -full; dffunmap; opt_clean; check -assert; write_smt2 -wires \"$out/head.smt2\""
grep -q 'yosys-smt2-assert' "$out/head.smt2"
grep -q 'yosys-smt2-cover' "$out/head.smt2"
grep -q 'yosys-smt2-assume' "$out/head.smt2"
yosys-smtbmc -s bitwuzla --noprogress -t 17 -m check "$out/head.smt2"
yosys-smtbmc -s bitwuzla --noprogress -c -t 17 -m check "$out/head.smt2"
