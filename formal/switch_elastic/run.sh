#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p "$1"
out=$(realpath "$1")
yosys -m slang -p "read_slang --no-implicit-memories -Irtl --top switch_elastic_check rtl/groq_dragonfly_8chip_cluster.sv formal/switch_elastic/check.sv; prep -top switch_elastic_check -flatten; async2sync; opt; dffunmap; opt_clean; check -assert; write_smt2 -wires $out/elastic.smt2" > "$out/yosys.log"
for prop in assert cover; do grep -q "yosys-smt2-$prop" "$out/elastic.smt2"; done
timeout 60 yosys-smtbmc -s bitwuzla --noprogress -t 16 -m switch_elastic_check "$out/elastic.smt2"
timeout 60 yosys-smtbmc -s bitwuzla --noprogress -i -t 2 -m switch_elastic_check "$out/elastic.smt2"
timeout 60 yosys-smtbmc -s bitwuzla --noprogress -t 16 -c -m switch_elastic_check "$out/elastic.smt2"
