#!/usr/bin/env bash
# Require both exact graph matching and the TT simulation model truth table.
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
src=$(realpath "$1")
leaf=$(realpath "$2")
out=$(realpath -m "$3")
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD" OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
cells="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
files=("${cells}"_{OA,SIMPLE}_RVT_TT_201020.v "$F/tb_native_mxm_symmetry.sv")
sha256sum "${files[@]}" "$F/native_mxm_reuse.py" "$src" "$leaf" >inputs.sha256
python3 -B - "$REPO/docs/native_cluster_rebind.json" "${files[@]:0:2}" <<'PY'
import json,sys,hashlib
from pathlib import Path
models=json.loads(Path(sys.argv[1]).read_text())["models_sha256"]
for f in map(Path,sys.argv[2:]):
    if hashlib.sha256(f.read_bytes()).hexdigest()!=models[f.name]:raise ValueError(f)
PY
vcs -full64 -sverilog -timescale=1ns/1ps -top tb_native_mxm_symmetry -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" -j1 "${files[@]}" >compile.log 2>&1
./simv >sim.log 2>&1
grep -Fx 'MXM_SYMMETRY_PASS vectors=64 pairs=7' sim.log
python3 -B "$F/native_mxm_reuse.py" "$src" "$leaf" >graph.json
sha256sum --quiet -c inputs.sha256
cat graph.json
