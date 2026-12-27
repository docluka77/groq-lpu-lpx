#!/usr/bin/env bash
# Direct DOT RTL -> DC Ultra + native SVF -> Formality. Example library only.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh output directory}")
flow=$REPO/synth/dc_fm_openroad
rtl=$REPO/rtl/groq_mxfp8_nvfp4_dot_engine.sv
lib=${GROQ_SYN_ROOT:?set GROQ_SYN_ROOT to the DC installation}/libraries/syn
export OR_CPUS=${OR_CPUS%%[,-]*}
[[ $OR_CPUS =~ ^[0-9]+$ ]]
taskset -pc "$OR_CPUS" $$ >/dev/null
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
mkdir "$out"
cd "$out"
mkdir dc scratch
export GROQ_FM_VERIFY_LIMIT=${GROQ_FM_VERIFY_LIMIT:-0:42:00}
[[ $GROQ_FM_VERIFY_LIMIT =~ ^[0-9]+:[0-5][0-9]:[0-5][0-9]$ ]]
stage=dc
finish() {
  local rc=$?
  trap - EXIT
  shopt -s nullglob
  printf 'stage=%s exit=%s\n' "$stage" "$rc" >status.txt
  sha256sum status.txt host.log source.sha256 inputs.sha256 ./*.log fm/*.rpt >reports.sha256
  exit "$rc"
}
trap finish EXIT
export TMPDIR="$out/scratch" TEMP="$out/scratch" TMP="$out/scratch"
{ date -u; hostname; echo "verify_limit=$GROQ_FM_VERIFY_LIMIT"; git -C "$REPO" rev-parse HEAD; taskset -pc $$; ps -p $$ -o pid,pgid,lstart; } >host.log
sha256sum "$rtl" "$lib"/{class.db,gtech.db,dw_foundation.sldb} \
  "$flow"/{flow_env.sh,dc_dot_ultra.tcl,run_dot_dc.sh,fm_local.sh,fm_equiv.tcl} >source.sha256
cp "$rtl" dot.sv
sha256sum dot.sv >inputs.sha256
dc_shell -no_gui -f "$flow/dc_dot_ultra.tcl" >dc.log 2>&1
if grep -E '^[[:space:]]*Error:' dc.log; then exit 1; fi
grep -Fx 'DOT_DC_ULTRA_WRITTEN' dc.log
for p in dc/dot.{v,ddc,sdc,svf} dc/{qor,area,timing,reference,check_design}.rpt; do
  test -s "$p"
  sha256sum "$p" >>inputs.sha256
done
sha256sum --quiet -c inputs.sha256 source.sha256
export FM_TOP=groq_mxfp8_nvfp4_dot_engine FM_OUT="$out/fm" FM_RTL_FILES=dot.sv
export FM_GATE_NETLIST="$out/dc/dot.v" FM_PARAMS=P_LANES=16
export FM_LIB_MODE=dc_db FM_SVF="$out/dc/dot.svf" FM_HIER_LEAF="" FM_MERGE_DUP_REGS=0
export FM_SCRIPT="$flow/fm_equiv.tcl"
stage=fm
source "$flow/fm_local.sh"
stage=audit
sha256sum --quiet -c inputs.sha256 source.sha256
cmp dot.sv "$rtl"
if grep -E '^[[:space:]]*Error:|^Verification (FAILED|INCONCLUSIVE|NOT RUN)' fm.log; then exit 1; fi
grep -Fx "FM_EQUIV_PASS top=$FM_TOP mode=dc_db" fm.log
grep '^Verification SUCCEEDED' fm.log
grep '^No unmatched points' fm/unmatched.rpt
grep -F '0(0) Unmatched reference(implementation) compare points' fm.log
grep 'Passing compare points' fm.log
stage=complete
echo DOT_DC_LEC_PASS
