#!/usr/bin/env bash
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
base=$(realpath "$1")
mem=$(realpath "$2")
mxm=$(realpath "$3")
out=$(realpath -m "$4")
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD" OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
(cd "$base";sha256sum --quiet -c inputs.sha256)
python3 -B - "$REPO/docs" "$base" "$mem" "$mxm" <<'PY'
import json,sys,hashlib
from pathlib import Path
doc,base,mem,mxm=map(Path,sys.argv[1:])
def verify(path,files,hashes):
    for name in files:
        if hashlib.sha256((path/name).read_bytes()).hexdigest()!=hashes[name]:raise ValueError(name)
verify(base,("floorplan.odb","floorplan.sdc"),json.loads((doc/"native_lpu_blocks_1.json").read_text())["sha256"])
verify(mem,("groq_native_lmem_tt.lib","groq_native_lmem_ss.lib"),json.loads((doc/"native_views_2ns.json").read_text())["native_lmem"]["views"]["sha256"])
verify(mxm,("mxm_tt.lib","mxm_ss.lib"),json.loads((doc/"native_mxm_control_views.json").read_text())["sha256"])
PY
sed -n '/^puts "=== OR_METRICS_BEGIN /,$p' "$F/openroad_pr.tcl" >metrics.tcl
cp "$F/native_lpu_route.tcl" run.tcl
sha256sum "$base"/floorplan.{odb,sdc} "$mem"/groq_native_lmem_{tt,ss}.lib \
    "$mxm"/mxm_{tt,ss}.lib run.tcl metrics.tcl >inputs.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=16g --memory-swap=16g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$base:/base:ro" \
    -v "$mem:/mem:ro" -v "$mxm:/mxm:ro" -v "$ASAP7_PDK:/asap7:ro" \
    -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /work/run.tcl' >openroad.log 2>&1
sha256sum --quiet -c inputs.sha256
grep -Fx 'LPU_CTS_DONE' openroad.log
test -s post_cts.odb && test -s post_cts.sdc
if grep -Eq '^\[ERROR|ORD-2011' openroad.log;then exit 1;fi
