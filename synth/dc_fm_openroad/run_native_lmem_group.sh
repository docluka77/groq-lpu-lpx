#!/usr/bin/env bash
# Successive LPU MEM ECOs from the measured replicated-select checkpoint.
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
base=$(realpath "${1:?LPU MEM wrapper route directory}")
out=$(realpath -m "${2:?new output directory}")
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out";mkdir native_lmem;cd native_lmem
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD"
python3 -B - "$base" <<'PY'
from hashlib import sha256
from pathlib import Path
import sys,json
p=Path(sys.argv[1])
s=json.loads((p/'route.json').read_text())
if (s['top'],s['macros'],s['period_ns'])!=('groq_native_lmem',16,2):
    raise ValueError('wrong LPU MEM checkpoint')
for k in ['global.sdc','global.odb','groq_native_lmem_mapped.v']:
    if sha256((p/k).read_bytes()).hexdigest()!=s['sha256'][k]:
        raise ValueError('stale checkpoint '+k)
PY
cp "$base/groq_native_lmem_mapped.v" .
case "${3:-group}" in
    group) cp "$F/native_lmem_group.tcl" eco.tcl ;;
    launch) cp "$F/native_lmem_launch.tcl" eco.tcl ;;
    east) cp "$F/native_lmem_east.tcl" eco.tcl ;;
    *) echo "Expected group, launch or east" >&2; exit 1 ;;
esac
sed -n '/^puts "=== OR_METRICS_BEGIN /,$p' "$F/openroad_pr.tcl" >metrics.tcl
sha256sum "$base"/{global.sdc,global.odb,groq_native_lmem_mapped.v} "$PWD"/{eco.tcl,metrics.tcl} >base.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=6g --memory-swap=6g --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$base:/base:ro" -v "$ASAP7_PDK:/asap7:ro" -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /work/eco.tcl' >openroad.log 2>&1
sha256sum --quiet -c base.sha256
python3 -B "$F/native_bank_grt.py" "$PWD" "$ASAP7_PDK" >route.json
python3 -B "$F/native_memory_ties.py" "$PWD" >ties.json
grep -E 'slack_ps|slew|capacitance' route.json
python3 -B "$F/native_memory_clocks.py" routed_netlist.v 1889 16 >clock.json
bash "$F/run_matrix_gate.sh" "$PWD" "$out/gate"
if [[ ${3:-group} == east ]];then
    python3 -B "$F/native_lmem_ports.py" "$base" "$PWD" >ports.json
fi
