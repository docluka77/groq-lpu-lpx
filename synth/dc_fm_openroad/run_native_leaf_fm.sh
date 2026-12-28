#!/usr/bin/env bash
# Compare the seven standalone implementations used under the outer cluster root.
set -euo pipefail
flow=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$flow/flow_env.sh"
dst=$(realpath -m "${1:?new output directory}")
elab=$(realpath "${2:?full cluster elaboration directory}")
parts=$(realpath "${3:?partition export directory}")
partition=${4:-mapped2}
export OR_CPUS=${OR_CPUS%%,*} OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
test ! -e "$dst"
(cd "$elab"; sha256sum --quiet -c inputs.sha256)
cd "$REPO"
files=$(grep -v '^+' uvm_tb/vcs/native_layer/dut.f | xargs)
for f in $files rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv; do
    cmp "$f" "$elab/$f"
done
cmp "$flow/native_fakeram_bb.sv" "$elab/native_fakeram_bb.sv"
mkdir "$dst"
sha256sum "$flow"/{run_native_leaf_fm.sh,native_leaf_fm.tcl} "$parts/assembled.json" >"$dst/sources.sha256"
for block in groq_native_rows groq_native_rows_W8 groq_q12_exp groq_q12_root groq_q12_div groq_vxm_q12_lane groq_sxm_slice_P_ELEM_BITS32_P_STREAM_WIDTH512; do
    (
        echo "LEAF_BEGIN $block $(date +%T)"
        out=$dst/$block
        mkdir "$out" "$out/rtl" "$out/sram_ip"
        for f in $files rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv native_fakeram_bb.sv; do
            cp "$elab/$f" "$out/$f"
        done
        cd "$out"
        export FM_TOP="$block" FM_SCRIPT="$flow/native_leaf_fm.tcl"
        export FM_RTL_FILES="native_fakeram_bb.sv $files"
        export FM_GATE_NETLIST="$parts/$partition/verilog/$block.v" FM_SVF="$parts/$partition/guidance/$block.svf"
        test -s "$FM_GATE_NETLIST"
        test -s "$FM_SVF"
        python3 -B - "$parts/assembled.json" "$FM_TOP" "$FM_GATE_NETLIST" <<'PY'
from pathlib import Path
from hashlib import sha256
import json,sys
b,=[b for b in json.load(open(sys.argv[1]))['blocks'] if b['design']==sys.argv[2]]
if b["references"] or b["gate_sha256"]!=sha256(Path(sys.argv[3]).read_bytes()).hexdigest():
    raise ValueError(b)
PY
        sha256sum $FM_RTL_FILES rtl/groq_banked_sram.sv rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv "$FM_GATE_NETLIST" "$FM_SCRIPT" "$FM_SVF" > inputs.sha256
        source "$flow/fm_local.sh"
        sha256sum --quiet -c inputs.sha256
        if grep '^Error:' fm.log;then exit 1;fi
        test -s black_boxes.rpt
        if grep -E 'Instances : [1-9]' black_boxes.rpt;then exit 1;fi
        grep '^Verification SUCCEEDED' fm.log
        grep 'Passing compare points' fm.log
        grep '^No unmatched points' unmatched.rpt
        echo "LEAF_DONE $block $(date +%T)"
    )
done
sha256sum --quiet -c "$dst/sources.sha256"
echo LEAVES_PASS
