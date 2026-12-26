#!/usr/bin/env bash
# Dual LPU simulation and direct RTL comparison against the frozen parent.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
out=$(realpath -m "${1:?fresh NIM output directory}")
mode=${2:-vcs}
base=d28a409aad91e27aa78a272230b76099fdca6e7c
mkdir "$out"
cd "$REPO"
mapfile -t paths < <(sed -n -E '/^(rtl|sram_ip)\//p; /^rtl\/groq_lpu_top.sv$/q' uvm_tb/vcs/chip_commercial/sources.f)
test "${paths[-1]}" = rtl/groq_lpu_top.sv
extra=rtl/groq_mxm_zero_select.sv
tb=uvm_tb/vcs/nim_preselect/tb.sv
{
  date -u
  hostname
  echo "Reference $base CPUs $OR_CPUS PID $$"
  git rev-parse HEAD
} >"$out/host.log"
mkdir "$out/ref" "$out/impl" "$out/tmp"
export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp"
for f in "${paths[@]}" "$extra"; do
  mkdir -p "$out/ref/${f%/*}" "$out/impl/${f%/*}"
  git show "$base:$f" >"$out/ref/$f"
  cp "$f" "$out/impl/$f"
  if [[ $f != rtl/groq_nim_realsync.sv && $f != rtl/groq_lpu_top.sv && $f != sram_ip/groq_mem_slice.sv ]]; then
    cmp "$out/ref/$f" "$f"
  fi
done
sha256sum "${paths[@]}" "$extra" "$tb" "$flow/run_nim_preselect.sh" >"$out/source.sha256"
cd "$out"
sha256sum ref/{rtl,sram_ip}/*.sv impl/{rtl,sram_ip}/*.sv >inputs.sha256
if [[ $mode == vcs || $mode == vcs-pipe ]]; then
  opts=()
  config="vxm_pipe=0 pc_row=0"
  if [[ $mode == vcs-pipe ]]; then
    opts=(+define+NIM_PIPELINE)
    config="vxm_pipe=1 pc_row=1"
  fi
  sed -e 's/GROQ_NIM_REALSYNC_SV/GROQ_NIM_REALSYNC_REF_SV/g' \
      -e 's/\bgroq_nim_realsync\b/groq_nim_realsync_ref/g' ref/rtl/groq_nim_realsync.sv >nim_ref.sv
  # The current LPU also carries the MEM lookahead. Compile the archived
  # memory slice separately so the reference always sees its own decoder.
  sed -e 's/\bgroq_mem_slice\b/groq_mem_slice_ref/g' ref/sram_ip/groq_mem_slice.sv >mem_ref.sv
  sed -e 's/\bgroq_mem_slice\b/groq_mem_slice_ref/g' \
      -e 's/GROQ_LPU_TOP_SV/GROQ_LPU_TOP_REF_SV/g' \
      -e 's/\bgroq_nim_realsync\b/groq_nim_realsync_ref/g' \
      -e 's/\bgroq_lpu_top\b/groq_lpu_top_ref/g' ref/rtl/groq_lpu_top.sv >lpu_ref.sv
  grep -q '^module groq_lpu_top_ref #' lpu_ref.sv
  grep -q '^  groq_nim_realsync_ref #' lpu_ref.sv
  test "$(grep -c '^  groq_mem_slice_ref #' lpu_ref.sv)" = 2
  sha256sum nim_ref.sv mem_ref.sv lpu_ref.sv >> inputs.sha256
  taskset -c "$OR_CPUS" vcs "${opts[@]}" -full64 -sverilog -timescale=1ns/1ps +incdir+impl/rtl +incdir+impl/sram_ip \
    "${paths[@]/#/impl/}" nim_ref.sv mem_ref.sv lpu_ref.sv "$REPO/$tb" -top nim_preselect_tb -o simv >build.log 2>&1
  taskset -c "$OR_CPUS" ./simv >run.log 2>&1
  grep -Fx "NIM_PRESELECT_CONFIG $config" run.log
  grep '^NIM_PRESELECT_PASS ' run.log
  if grep -Eq '^(Fatal:|Error-|Error:|Assertion .*failed)' run.log;then exit 1;fi
elif [[ $mode == fm ]]; then
  export FM_SCRIPT=$flow/fm_nim_preselect.tcl
  export NIM_SOURCES="${paths[*]}"
  sha256sum "$FM_SCRIPT" >> inputs.sha256
  source "$flow/fm_local.sh"
  if grep '^Error:' fm.log;then exit 1;fi
  grep -x 'NIM_PRESELECT_RTL_PASS' fm.log
  grep '^Verification SUCCEEDED' fm.log
  grep 'Passing compare points' fm.log
  grep '^No unmatched points' unmatched.rpt
else
  echo "Use vcs, vcs-pipe or fm" >&2
  exit 2
fi
sha256sum --quiet -c inputs.sha256
cd "$REPO"
sha256sum --quiet -c "$out/source.sha256"
