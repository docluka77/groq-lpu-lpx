#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir "$1"
out=$(realpath "$1")
python3 -B formal/matvec_schedule/tail.py "$out/tail.sv"
yosys -m slang -p "read_slang --top tail $out/tail.sv; prep -top tail -flatten; async2sync; opt; dffunmap; opt_clean; check -assert; write_smt2 -wires $out/tail.smt2" > "$out/yosys.log"
for prop in assert cover;do grep -q "yosys-smt2-$prop" "$out/tail.smt2";done
for mode in '' -c;do
    timeout 90 yosys-smtbmc -s bitwuzla --noprogress -t 40 $mode -m tail "$out/tail.smt2"
done
