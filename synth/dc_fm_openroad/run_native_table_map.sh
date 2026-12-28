#!/usr/bin/env bash
# Continue a verified native coarse checkpoint in disjoint output paths.
set -euo pipefail
flow=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$flow/flow_env.sh"
base=$(realpath "${1:?native_cluster directory containing coarse.il}")
out=$(realpath -m "${2:?new stage output directory}")
export OR_CPUS=${OR_CPUS%%,*} OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
test ! -e "$out"
cd "$REPO"
sha256sum --quiet -c "$base/inputs.sha256"
python3 -B - "$REPO/docs/native_coarse_map.json" "$base" <<'PY'
from pathlib import Path
from hashlib import sha256
import sys,json
for file,metadata in json.load(open(sys.argv[1]))["checkpoints"].items():
    if sha256((Path(sys.argv[2])/file).read_bytes()).hexdigest()!=metadata["sha256"]:
        raise ValueError(file)
PY
mkdir -p "$out"
cd "$out"
cp "$base/inputs.sha256" .
sha256sum "$base/coarse.il" "$flow"/native_table_{lower,probe}.py > sources.sha256
yosys -Q -T -q -l ready.log -p "
read_rtlil $base/coarse.il; hierarchy -check -top groq_native_cluster
opt -fast -full; memory_map; opt -full; check -assert
tee -o ready.stat stat -top groq_native_cluster
write_rtlil ready.il"
sha256sum ready.il ready.stat > ready.sha256
python3 -B "$flow/native_table_lower.py" ready.il aligned.il > align.json
python3 -B "$flow/native_table_probe.py" ready.il aligned.il align.json
yosys -Q -T -q -l test.log -p 'read_rtlil probe.il; hierarchy -check -top tables; check -assert; bmuxmap; write_verilog -noattr probe.v'
iverilog -g2012 -s probe_tb -o probe.vvp probe.v probe_tb.sv
vvp probe.vvp | tee test.out
grep '^NATIVE_TABLES_PASS' test.out
sha256sum aligned.il align.json probe.il probe.v probe_tb.sv test.out > align.sha256
yosys -Q -T -q -l synth.log -p '
read_rtlil aligned.il; hierarchy -check -top groq_native_cluster; check -assert
tee -o aligned.stat stat -top groq_native_cluster'
sha256sum --quiet -c sources.sha256 ready.sha256 align.sha256
cd "$REPO"
sha256sum --quiet -c "$out/inputs.sha256"
echo ALIGNED_READY
