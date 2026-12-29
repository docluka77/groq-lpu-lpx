#!/usr/bin/env bash
# Refresh the outer comparison with the new synthesized IMEM and SVF.
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd -P)
source "$flow/flow_env.sh"
prior=$(realpath "${1:?previous checked outer proof}")
assembly=$(realpath "${2:?linked tier directory}")
part=$(realpath "${3:?new native IMEM DC and FM run}")
out=$(realpath -m "${4:?fresh FM directory}")
export OR_CPUS=${OR_CPUS%%[,-]*} OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out";mkdir rtl sram_ip
export TMPDIR="$out" TEMP="$out" TMP="$out"
for root in "$assembly" "$prior" "$part"; do (cd "$root";sha256sum --quiet -c inputs.sha256);done
grep -Fx 'Verification SUCCEEDED' "$prior/fm.log" "$part/fm.log"
grep -Fxq 'Verification SUCCEEDED' "$part/fm.log"
grep -Fxq 'Verification SUCCEEDED' "$prior/fm.log"
cp "$prior"/{ops.names,proof.tcl} .
export FM_RTL_FILES="native_fakeram_bb.sv $(grep -v '^+' "$REPO/uvm_tb/vcs/native_layer/dut.f"|xargs)"
for k in $FM_RTL_FILES rtl/groq_{banked_sram,switch_elastic,mxm_zero_select}.sv;do
    if [[ "$k" == rtl/groq_native_imem.sv ]];then
        cmp "$REPO/$k" "$part/$k"
        cp "$part/$k" "$k"
    elif [[ "$k" == rtl/groq_pcie_c2c_dma.sv ]];then
        cp "$REPO/$k" "$k"
    else
        if [[ $k == native_fakeram_bb.sv ]];then cmp "$prior/$k" "$part/$k";fi
        cp "$prior/$k" "$k"
    fi
done
python3 -B - "$prior" "$assembly" "$part" "$REPO" <<'PY'
from pathlib import Path
import json,sys,re,hashlib
prior,assembly,part,repo=map(Path,sys.argv[1:])
def digest(b):
    return hashlib.sha256(b).hexdigest()
def ensure(c,k):
    if not c:raise RuntimeError(k)
for f,h in [('proof.tcl','bfe29c18f3cf831ee6ba5ad3f00df4870554f481879a0c76f08cf9a0b4fdb86d'),
            ('ops.names','8468ba8be98c0b317bb6ee783e2c114defc8ff3d1a61b91dd166c63edd170f93')]:
    ensure(digest(Path(f).read_bytes())==h,'proof changed '+f)
meta=json.loads((assembly/'joined.json').read_text())
evidence=json.loads((repo/'docs/native_prefetch_lec.json').read_text())
ensure(evidence['svf_sha256']==digest((part/'dc/groq_native_imem.svf').read_bytes()),'changed IMEM SVF')
ensure(meta['netlist_sha256']=='1eababae23940d9ce924e510a08b445df4132af9a4a8a4a78567c3faed6036bf','unreviewed cluster')
for k,h in meta['rtl'].items():
    ensure(digest((repo/k).read_bytes())==h,'changed RTL '+k)
# Preserve only the seven logic leaf stubs, the matrix shell stub and
# their specialized parent instance names from the audited outer proof.
ensure(digest((prior/'inputs.sha256').read_bytes())==
       '2b3ed861db6b48040f4a87e6457f9cf57b718993afa5fa27202d1e7c28b89a77','unreviewed cut inputs')
top=(repo/'rtl/groq_native_cluster.sv').read_text()
for before,after in [
    ('groq_linear32 #(.P_PROGRAM(1)) mac(', 'groq_linear32_P_PROGRAM1 mac('),
    ('groq_sxm_slice #(.P_ELEM_BITS(32),.P_STREAM_WIDTH(512)) sxm(', 'groq_sxm_slice_P_ELEM_BITS32_P_STREAM_WIDTH512 sxm('),
    ('groq_native_rows #(.W(8)) block_rf(', 'groq_native_rows_W8 block_rf(')]:
    ensure(top.count(before)==1,'wrong boundary')
    top=top.replace(before,after)
ensure(Path('rtl/groq_native_cluster.sv').read_text()==top,'changed parent')
img=(assembly/'groq_native_cluster_dc.v').read_bytes()
ensure(digest(img)==meta['netlist_sha256'],'bad merged image')
imem=img[:-meta['unchanged_bytes']]
ensure(imem.count(b'\n  fakeram7_2048x39 ')==512,'RAM loss')
old=(prior/'outer.v').read_bytes()
ensure(digest(old)=='37166f553a8fdb73fe2caafd45965f7fefc7b2b5aa3b205484f1bc1efed3ba34','bad previous proof')
selected=[]
headers=[]
for blk in re.split(rb'(?=^/{61,}\n// Created by:)',old,flags=re.M):
    if not blk.strip():continue
    names=re.findall(rb'^module (\S+) \(',blk,re.M)
    ensure(len(names)>0,'missing root')
    root=names[-1].decode()
    if root in meta['replaced']:
        headers.append(root)
    else:
        # A stub can be adjacent to a real partition without a DC banner.
        for m in re.finditer(rb'^module (\S+) \(.*?^endmodule',blk,re.M|re.S):
            body=m[0]
            if b'\n  wire ' not in body:
                ensure(body.split(b'endmodule')[0].rstrip() in img,'missing stub '+str(m[1]))
            else:
                ensure(body in img,'changed definition '+str(m[1]))
        selected.append(blk)
ensure(set(headers)==set(meta['replaced']) and len(headers)==3,'bad old cut '+str(headers))
new=imem+b''.join(selected)
ensure(new.count(b'module groq_native_imem (')==1,'duplicate IMEM')
Path('outer.v').write_bytes(new)
print('OUTER_REFRESH',len(selected),digest(new))
PY
export FM_TOP=groq_native_cluster FM_GATE_NETLIST="$out/outer.v" FM_SCRIPT="$out/proof.tcl"
mapfile -t rest < <(awk '/\.svf$/{print $2}' "$prior/inputs.sha256"|tail -n +4)
test "${#rest[@]}" = 8
export FM_SVF="$part/dc/groq_native_imem.svf ${rest[*]}"
sha256sum $FM_RTL_FILES rtl/groq_{banked_sram,switch_elastic,mxm_zero_select}.sv "$FM_GATE_NETLIST" "$FM_SCRIPT" $FM_SVF ops.names >inputs.sha256
if [[ ${NATIVE_PREPARE_ONLY:-0} == 1 ]]; then exit 0;fi
source "$flow/fm_local.sh"
sha256sum --quiet -c inputs.sha256
if grep '^Error:' fm.log;then exit 1;fi
grep -Fx 'FM_OUTER_WITH_CUTS top=groq_native_cluster' fm.log
grep -Fx 'No unmatched points.' unmatched.rpt
grep -Fx 'No unmatched points.' after.rpt
grep -E '^ +[0-9]+ Passing compare points' complete_status.rpt
grep -Fx 'Verification SUCCEEDED' complete_status.rpt
grep -F 'Verify points: None' final_selection.rpt
grep -F "Don't verify points:   None" final_exclusions.rpt
python3 -B "$flow/native_prefetch_population.py" "$prior" "$out" >verified.json
echo NATIVE_PREFETCH_OUTER_PASS
