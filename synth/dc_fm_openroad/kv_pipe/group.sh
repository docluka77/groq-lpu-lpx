#!/usr/bin/env bash
# Group the 576 KV_PIPE data register clocks after restoring the missing clock.
set -euo pipefail
F=$(cd "$(dirname "$0")/.." && pwd -P)
source "$F/flow_env.sh"
base=$(realpath "${1:?KV_PIPE route directory}")
out=$(realpath -m "${2:?new output directory}")
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out";mkdir native_kv;cd native_kv
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD"
python3 -B - "$base" <<'PY'
from hashlib import sha256
from pathlib import Path
import sys,json
p=Path(sys.argv[1])
s=json.loads((p/'route.json').read_text())
if (s['top'],s['macros'],s['period_ns'])!=('groq_native_kv',64,2):
    raise ValueError('wrong KV checkpoint')
for k in ['global.sdc','global.odb','groq_native_kv_mapped.v']:
    if sha256((p/k).read_bytes()).hexdigest()!=s['sha256'][k]:
        raise ValueError('stale checkpoint '+k)
PY
test "$(sha256sum "$base/groq_native_kv_mapped.v" |cut -d' ' -f1)" = 680ae477acff1ccfae06071413a3616f536641eed4da6e3fe25ed11b437a803c
test "$(sha256sum "$REPO/uvm_tb/vcs/native_sram/tb_gate_kv.sv" |cut -d' ' -f1)" = 082880017baa0ce4c7addf4eddff9aa0bfc6cb8118aa577a07a43e489c2d7397
test "$(sha256sum "$base/routed_netlist.v" |cut -d' ' -f1)" = 5367c3f1daf1ca2114c1a1a4afbde31ebe4e21b371c29ca58c9143353af49710
python3 -B "$F/native_memory_clocks.py" "$base/routed_netlist.v" 584 64 >prior_clocks.json
cp "$base/groq_native_kv_mapped.v" .
cp "$F/kv_pipe/group.tcl" eco.tcl
sed -n '/^puts "=== OR_METRICS_BEGIN /,$p' "$F/openroad_pr.tcl" >metrics.tcl
sha256sum "$base"/{global.sdc,global.odb,groq_native_kv_mapped.v} "$PWD"/{eco.tcl,metrics.tcl} >base.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=7g --memory-swap=7g --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$base:/base:ro" -v "$ASAP7_PDK:/asap7:ro" -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /work/eco.tcl' >openroad.log 2>&1
sha256sum --quiet -c base.sha256
python3 -B "$F/native_bank_grt.py" "$PWD" "$ASAP7_PDK" >route.json
python3 -B "$F/native_memory_ties.py" "$PWD" >ties.json
python3 -B "$F/native_memory_clocks.py" routed_netlist.v 584 64 >clock.json
grep -E 'slack_ps|slew|capacitance' route.json
bash "$REPO/uvm_tb/vcs/native_sram/run_gate.sh" kv "$PWD" "$out/gate"
python3 -B - <<'PY'
import json
from pathlib import Path
r=json.loads(Path("route.json").read_text())
if (r["period_ns"]!=2 or any(r["overflow"]) or any(r["electrical"].values()) or
        any(p["slack_ps"]<=0 or p["nonpositive_paths"] for p in r["paths"].values())):
    raise ValueError("timing or routing violation")
PY
