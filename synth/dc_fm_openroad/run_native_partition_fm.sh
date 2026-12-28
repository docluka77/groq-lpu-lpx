#!/usr/bin/env bash
# Compare a complete, checked partition export against the original sources.
set -euo pipefail
flow=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$flow/flow_env.sh"
out=$(realpath -m "${1:?new FM workspace}")
elab=$(realpath "${2:?elaboration directory}")
root=$(realpath "${3:?partition directory}")
shift 3
export OR_CPUS=${OR_CPUS%%,*} OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
test ! -e "$out"
mkdir "$out"
mkdir "$out/rtl" "$out/sram_ip"
(cd "$elab"; sha256sum --quiet -c inputs.sha256)
cd "$REPO"
files=$(grep -v '^+' uvm_tb/vcs/native_layer/dut.f | xargs)
for f in $files rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv; do
    cmp "$f" "$elab/$f"
    cp "$f" "$out/$f"
done
cmp "$flow/native_fakeram_bb.sv" "$elab/native_fakeram_bb.sv"
cp "$flow/native_fakeram_bb.sv" "$out/"
export FM_RTL_FILES="native_fakeram_bb.sv $files" FM_TOP=${FM_TOP:-groq_native_cluster}
case "$FM_TOP" in
    groq_native_cluster) count=944 ;;
    groq_native_imem) count=512 ;;
    groq_native_params) count=80 ;;
    groq_native_kv) count=64 ;;
    *) exit 2 ;;
esac
export FM_GATE_NETLIST="$out/${FM_TOP}_dc.v" FM_SCRIPT="$flow/native_partition_fm.tcl"
cd "$root"
# Always reassemble and audit the exact DDC exports being consumed.
if [[ "$FM_TOP" == groq_native_cluster ]]; then
    python3 -B "$flow/native_dc_assemble.py" "$FM_GATE_NETLIST" "$@" > "$out/assembled.json"
    cmp "$FM_GATE_NETLIST" groq_native_cluster_dc.v
else
    python3 -B "$flow/native_dc_assemble.py" --subtree "$FM_TOP" "$FM_GATE_NETLIST" "$@" > "$out/assembled.json"
fi
python3 -B - "$out/assembled.json" "$count" > "$out/implementation.txt" <<'PY'
from pathlib import Path
import json
import sys
data=json.loads(Path(sys.argv[1]).read_text())
if data["expanded_instances"]["fakeram7_2048x39"]!=int(sys.argv[2]):
    raise ValueError("SRAM count")
for b in data["blocks"]:
    print(b["design"])
PY
guidance=()
while IFS= read -r design; do
    svfs=()
    for stage in "$@"; do
        path="$root/$stage/guidance/$design.svf"
        if test -s "$path"; then svfs+=("$path"); fi
    done
    test "${#svfs[@]}" -le 1
    if (( ${#svfs[@]} )); then guidance+=("${svfs[0]}"); fi
done < "$out/implementation.txt"
# The first 20 checkpoints predate the per-design SVF sessions.
test "${#guidance[@]}" -gt 0
if [[ "$FM_TOP" == groq_native_cluster ]]; then test "${#guidance[@]}" = 22; fi
# Preserve the exact implementation. Optional leaf-only guidance avoids
# processing rewritten boundary sources in the full-cluster SVF session.
case "${NATIVE_FM_SVF:-all}" in
    all) ;;
    leaves)
        test "$FM_TOP" == groq_native_cluster
        selected=()
        for path in "${guidance[@]}"; do
            case "${path##*/}" in
                groq_dragonfly_8chip_cluster_0_0_0.svf|groq_native_cluster.svf) continue ;;
            esac
            selected+=("$path")
        done
        test "${#selected[@]}" = 20
        guidance=("${selected[@]}")
        ;;
    *) exit 2 ;;
esac
export FM_SVF="${guidance[*]}"
cd "$out"
sha256sum $FM_RTL_FILES rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv "$FM_SCRIPT" "$FM_GATE_NETLIST" "${guidance[@]}" > inputs.sha256
source "$flow/fm_local.sh"
if grep '^Error:' fm.log; then exit 1; fi
grep "^FM_EQUIV_PASS top=$FM_TOP" fm.log
grep '^Verification SUCCEEDED' fm.log
grep 'Passing compare points' fm.log
grep '^No unmatched points' unmatched.rpt
python3 -B - "$FM_TOP" "$count" <<'PY'
from pathlib import Path
import re
import sys
top,count=sys.argv[1:]
text=Path('black_boxes.rpt').read_text()
groups=re.findall(r'^(\S[^\n]*)\n\s*Instances : (\d+)(?: of (\d+))?', text, re.M)
if [(name.split(),n,total) for name,n,total in groups if int(n)] != [(['s','fakeram7_2048x39'],count,count)]*2:
    raise ValueError(groups)
for prefix in ['i','r']:
    paths=re.findall(r'^ +'+prefix+r':/WORK/'+top+r'/(\S+)', text, re.M)
    if len(set(paths))!=int(count) or len(paths)!=int(count):
        raise ValueError('unexpected black box instances in '+prefix)
PY
sha256sum --quiet -c inputs.sha256
echo NATIVE_PARTITION_LEC_PASS top=$FM_TOP
