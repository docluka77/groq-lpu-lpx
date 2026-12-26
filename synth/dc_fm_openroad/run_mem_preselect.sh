#!/usr/bin/env bash
# Compare the whole reduced LPU against the version immediately before address preselection.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow=$REPO/synth/dc_fm_openroad
out=$(realpath -m "${1:?fresh output directory}")
mode=${2:-fm}
base=a99c70dc3afbce48620afcc4483bac32554bf2f7
mkdir "$out"
cd "$REPO"
mapfile -t paths < <(sed -n -E '/^(rtl|sram_ip)\//p; /^rtl\/groq_lpu_top.sv$/q' uvm_tb/vcs/chip_commercial/sources.f)
test "${paths[-1]}" = rtl/groq_lpu_top.sv
extra=rtl/groq_mxm_zero_select.sv
{
  hostname
  date -u
  echo "Reference $base CPUs $OR_CPUS mode $mode"
  git rev-parse HEAD
  ps -p $$ -o pid,pgid,lstart
} >"$out/host.log"
mkdir "$out"/{ref,impl,scratch}
export TMPDIR=$out/scratch TMP=$out/scratch TEMP=$out/scratch
for f in "${paths[@]}" "$extra"; do
  mkdir -p "$out/ref/${f%/*}" "$out/impl/${f%/*}"
  git show "$base:$f" >"$out/ref/$f"
  cp "$f" "$out/impl/$f"
  if [[ $f != rtl/groq_lpu_top.sv && $f != sram_ip/groq_mem_slice.sv ]]; then
    cmp "$out/ref/$f" "$out/impl/$f"
  fi
done
sha256sum "${paths[@]}" "$extra" "$flow/run_mem_preselect.sh" >"$out/source.sha256"
cd "$out"
sha256sum ref/{rtl,sram_ip}/*.sv impl/{rtl,sram_ip}/*.sv >inputs.sha256
case "$mode" in
  fm)
    export FM_SCRIPT=$flow/fm_mem_preselect.tcl
    export MEM_SOURCES="${paths[*]}"
    sha256sum "$FM_SCRIPT" "$flow/fm_local.sh" >>inputs.sha256
    source "$flow/fm_local.sh"
    if grep '^Error:' fm.log;then exit 1;fi
    grep -x 'MEM_PRESELECT_RTL_PASS' fm.log
    grep '^Verification SUCCEEDED' fm.log
    grep 'Passing compare points' fm.log
    grep '^No unmatched points' unmatched.rpt
    ;;
  pairs|stress|stress-pipe)
    opts=()
    if [[ $mode == pairs ]]; then
      tb=$REPO/uvm_tb/vcs/mem_claim/issue_pairs.sv
      top=tb_mem_issue_pairs
      tag=MEM_ISSUE_PAIRS_PASS
    else
      tb=$REPO/uvm_tb/vcs/nim_preselect/tb.sv
      top=nim_preselect_tb
      tag=NIM_PRESELECT_PASS
      if [[ $mode == stress-pipe ]]; then opts=(+define+NIM_PIPELINE); fi
    fi
    sed -e 's/\bgroq_mem_slice\b/groq_mem_slice_ref/g' ref/sram_ip/groq_mem_slice.sv >mem_ref.sv
    sed -e 's/GROQ_LPU_TOP_SV/GROQ_LPU_TOP_REF_SV/g' \
        -e 's/\bgroq_mem_slice\b/groq_mem_slice_ref/g' \
        -e 's/\bgroq_lpu_top\b/groq_lpu_top_ref/g' ref/rtl/groq_lpu_top.sv >lpu_ref.sv
    grep -q '^module groq_lpu_top_ref #' lpu_ref.sv
    test "$(grep -c '^  groq_mem_slice_ref #' lpu_ref.sv)" = 2
    sha256sum "$tb" mem_ref.sv lpu_ref.sv >>inputs.sha256
    taskset -c "$OR_CPUS" vcs "${opts[@]}" -full64 -sverilog -timescale=1ns/1ps +incdir+impl/rtl +incdir+impl/sram_ip \
      "${paths[@]/#/impl/}" mem_ref.sv lpu_ref.sv "$tb" -top "$top" -o simv >build.log 2>&1
    taskset -c "$OR_CPUS" ./simv >run.log 2>&1
    grep "^$tag " run.log
    if grep -Eq '^(Fatal:|Error-|Error:|Assertion .*failed)' run.log;then exit 1;fi
    ;;
  *) echo 'Use fm, pairs, stress or stress-pipe' >&2; exit 2 ;;
esac
sha256sum --quiet -c inputs.sha256
cd "$REPO"
sha256sum --quiet -c "$out/source.sha256"
