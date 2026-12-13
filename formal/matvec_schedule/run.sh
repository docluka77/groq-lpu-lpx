#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir "$1"
out=$(realpath "$1")
python3 -B formal/matvec_schedule/schedule.py > "$out/plan.json"
python3 -B - "$out/contract.sv" <<'PY'
import sys
from pathlib import Path
s=Path('rtl/groq_matvec_cluster.sv').read_text()
d=s[s.index('    // BEGIN generated'):s.index('    // END generated')]
with open(sys.argv[1],'x') as f:
    f.write(Path('formal/matvec_schedule/contract.sv').read_text().replace('    // @slots',d))
PY
yosys -m slang -p "read_slang --top contract rtl/groq_retire_port.sv $out/contract.sv; prep -top contract -flatten; async2sync; opt; dffunmap; opt_clean; check -assert; write_smt2 -wires $out/proof.smt2" > "$out/yosys.log"
for prop in assert cover;do grep -q "yosys-smt2-$prop" "$out/proof.smt2";done
for mode in '' -c;do
    timeout 240 yosys-smtbmc -s bitwuzla --noprogress -t 40 $mode -m contract --dump-vcd "$out/check$mode.vcd" "$out/proof.smt2"
done
