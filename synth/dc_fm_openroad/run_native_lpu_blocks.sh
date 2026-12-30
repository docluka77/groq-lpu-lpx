#!/usr/bin/env bash
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
src=$(realpath "$1")
mem=$(realpath "$2")
mxm=$(realpath "$3")
sim=$(realpath "$4")
chip="$5"
out=$(realpath -m "$6")
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD" OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
python3 -B - "$mem" "$REPO/docs/native_views_2ns.json" <<'PY'
from pathlib import Path
import json,sys,hashlib
base=Path(sys.argv[1])
ref=json.loads(Path(sys.argv[2]).read_text())["native_lmem"]["views"]["sha256"]
for name in ("groq_native_lmem.lef","groq_native_lmem_tt.lib","groq_native_lmem_ss.lib"):
    if hashlib.sha256((base/name).read_bytes()).hexdigest()!=ref[name]:raise ValueError(name)
PY
python3 -B "$F/native_mxm_route.py" "$mxm" "$sim" >views.json
python3 -B - "$REPO/docs" <<'PY'
from pathlib import Path
import json,sys
doc=Path(sys.argv[1])
result=json.loads(Path("views.json").read_text())
grt=json.loads((doc/"native_mxm_control.json").read_text())
for f,digest in grt["sha256"].items():
    if result["sha256"][f]!=digest:raise ValueError(f)
if result["gate"]!=json.loads((doc/"native_mxm_control_gate.json").read_text()):
    raise ValueError("wrong VCS control")
PY
python3 -B "$F/native_lpu_blocks.py" "$src" "$chip" lpu.v >cut.json
sha256sum "$src" lpu.v cut.json views.json "$mem"/groq_native_lmem{.lef,_tt.lib,_ss.lib} \
    "$mxm"/mxm{.lef,_tt.lib,_ss.lib} "$F"/{native_lpu_blocks.py,native_lpu_blocks.tcl,asap7_literal_ties.tcl} >inputs.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=10g --memory-swap=10g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$REPO:/repo:ro" \
    -v "$ASAP7_PDK:/asap7:ro" -v "$mem:/mem:ro" -v "$mxm:/mxm:ro" -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work \
    -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/native_lpu_blocks.tcl' >openroad.log 2>&1
sha256sum --quiet -c inputs.sha256
grep -Fx LPU_CUT_DONE openroad.log
test -s floorplan.v && test -s floorplan.odb && test -s floorplan.sdc

test -s block.lef
if grep -Eq '^\[ERROR|ORD-2011' openroad.log;then exit 1;fi
