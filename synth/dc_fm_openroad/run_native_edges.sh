#!/usr/bin/env bash
# Universal single-transition property, including the reset branch.
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd -P)
src=$(realpath "${1:?LPU proof directory}")
out=$(realpath -m "${2:?fresh output directory}")
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "${OR_CPUS%%[,-]*}" "$$"
mkdir "$out"
(cd "$src";sha256sum --quiet -c inputs.sha256)
cd "$out"
export TMPDIR="$out" TMP="$out" TEMP="$out"
cp "$src"/rtl/{groq_pkg.sv,groq_stream_fabric.sv} .
cp "$flow/native_fabric_edges.sv" .
sha256sum *.sv > sources.sha256
python3 -B - <<'PY'
from pathlib import Path
source=Path("groq_stream_fabric.sv").read_text()
for name,expr in (("east","east_valid_q[0][c] <= 1'b0;"),("west","west_data_q[P_NUM_SLICES-1][c] <= '0;")):
    assert source.count(expr)==1
    Path(name+".sv").write_text(source.replace(expr,expr.replace("0;","1;")))
PY
for kind in groq_stream_fabric east west;do
    proof=-verify
    if [[ $kind != groq_stream_fabric ]];then proof=-falsify;fi
    yosys -m slang -Q -l "$kind.log" -p "
      read_slang --top native_fabric_edges -DSYNTHESIS $kind.sv native_fabric_edges.sv;
      prep -flatten -top native_fabric_edges;
      async2sync; opt_clean;
      sat -seq 2 -prove-skip 1 -prove ingress 0 $proof -timeout 120
    " > "$kind.stdout" 2>&1
done
grep -F 'SAT proof finished - no model found: SUCCESS!' groq_stream_fabric.log
for kind in east west;do grep -F 'SAT proof finished - model found: FAIL!' "$kind.log";done
sha256sum --quiet -c sources.sha256
echo NATIVE_EDGE_PROOF_PASS
