#!/usr/bin/env bash
# Recheck a verified physical memory partition at a separate operating point.
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
base=$(realpath "${1:?verified memory route}")
out=$(realpath -m "${2:?new output directory}")
period_ps=${3:-2250}
case "$period_ps" in 2000|2250) ;; *) echo "Expected 2000 or 2250 ps" >&2;exit 2;; esac
part=$(basename "$base")
top=groq_$part
case "$part" in
    native_kv) dff=584;ram=64;;
    native_lmem) dff=1889;ram=16;;
    *) exit 2;;
esac
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out";mkdir "$part";cd "$part"
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD"
python3 -B "$F/native_bank_grt.py" "$base" "$ASAP7_PDK" |cmp - "$base/route.json"
cp "$base/${top}_mapped.v" .
cp "$F/native_memory_view.tcl" eco.tcl
python3 -B - "$base/global.sdc" "$period_ps" <<'PY'
from pathlib import Path
import sys
s=Path(sys.argv[1]).read_text()
key="create_clock -name core -period 2000.0000 [get_ports {clk}]"
if s.count(key)!=1:raise ValueError("expected the original 2 ns clock")
Path("bin.sdc").write_text(s.replace(key,key.replace("2000.0000",sys.argv[2]+".0000")))
PY
sed -n '/^puts "=== OR_METRICS_BEGIN /,$p' "$F/openroad_pr.tcl" >metrics.tcl
sha256sum "$base"/{global.sdc,global.odb,"${top}_mapped.v"} "$PWD"/{eco.tcl,metrics.tcl,bin.sdc} >base.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=7g --memory-swap=7g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$base:/base:ro" \
    -v "$ASAP7_PDK:/asap7:ro" -v "$PWD:/work" -e OR_TOP="$top" -e OR_VIEW_PS="$period_ps" \
    -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /work/eco.tcl' >openroad.log 2>&1
sha256sum --quiet -c base.sha256
cmp "$base/routed_netlist.v" routed_netlist.v
python3 -B "$F/native_bank_grt.py" "$PWD" "$ASAP7_PDK" >route.json
python3 -B "$F/native_memory_clocks.py" routed_netlist.v "$dff" "$ram" >clock.json
python3 -B "$F/native_memory_ties.py" "$PWD" >ties.json
grep -E 'slack_ps|slew|capacitance' route.json
sha256sum "$top.lef" "${top}_tt.lib" "${top}_ss.lib" >views.sha256
python3 -B "$F/native_memory_view.py" "$PWD" >views.json
