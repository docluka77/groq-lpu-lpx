#!/usr/bin/env bash
# Check the 8x8 IMEM after mapping with its registered row input enabled.
# Both implementations are compared to an independent binary-address model.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
root=$(realpath -m "${1:?new build root}")
mkdir "$root"
export OR_CPUS
bash "$flow/prove_icu_pc_row.sh" "$root/driver"
bash "$flow/prove_imem_pc_row.sh" "$root/consumer"
for kind in asap7_v dc_db; do (
  out="$root/$kind"
  mkdir "$out"
  cd "$out"
  ln -s "$REPO/rtl" rtl
  export FM_TOP=groq_imem_row_equiv FM_OUT="$out/fm" FM_LIB_MODE="$kind"
  export FM_RTL_FILES="$REPO/formal/groq_imem_row_equiv.sv"
  export FM_GATE_NETLIST="$out/impl.v" FM_PARAMS="" FM_HIER_LEAF="" FM_SVF=""
  export FM_SCRIPT="$flow/fm_equiv.tcl" FM_MERGE_DUP_REGS=0
  src="rtl/groq_pkg.sv rtl/groq_lpu_imem.sv"
  shim="$REPO/formal/groq_imem_row_gate.v"
  sha256sum $src "$FM_RTL_FILES" "$shim" "$FM_SCRIPT" "$flow"/{fm_local,run_imem_pc_row_lec}.sh > inputs.sha256
  if [[ $kind == asap7_v ]]; then
    lib="$ASAP7_PDK/lib_unpacked/asap7_rvt_tt_comb.lib"
    v="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
    export FM_ASAP7_STD_V="${v}_AO_RVT_TT_201020.v ${v}_INVBUF_RVT_TT_201020.v ${v}_OA_RVT_TT_201020.v $flow/asap7_seq_true.v ${v}_SIMPLE_RVT_TT_201020.v"
    sha256sum "$lib" "$flow/asap7_dff_map_R.v" $FM_ASAP7_STD_V >> inputs.sha256
    taskset -c "$OR_CPUS" yosys -m slang -q -l yosys.log -p "
      read_slang --single-unit --keep-hierarchy -DSYNTHESIS -Irtl --top groq_lpu_imem -G P_DEPTH=8 -G P_PC_ROW=1 $src
      hierarchy -check -top groq_lpu_imem
      synth -top groq_lpu_imem -noabc
      dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01
      techmap -map $flow/asap7_dff_map_R.v
      opt
      abc -liberty $lib -D 1200
      flatten
      setundef -zero
      clean -purge
      write_verilog -noattr mapped.v"
    gate=mapped.v
    test "$(grep -c '^  DFFASRHQNx1_ASAP7_75t_R ' "$gate")" = 9216
  else
    export DC_FILES="$src" DC_OUT="$out/dc" DC_TOP=groq_lpu_imem
    export DC_KEEP_HIER="" DC_PARAMS=P_DEPTH=8,P_PC_ROW=1 DC_PERIOD_NS=100.0 DC_FAST_MAP=1 DC_SVF=1
    sha256sum "$flow/dc_synth.tcl" >> inputs.sha256
    taskset -c "$OR_CPUS" dc_shell -no_gui -f "$flow/dc_synth.tcl" >dc.log 2>&1
    if grep '^Error:' dc.log; then exit 1; fi
    grep '^DC_SYNTH_DONE top=groq_lpu_imem' dc.log
    gate=dc/groq_lpu_imem_dc.v
    # Keep SVF for the native IMEM. The external verification shell changes
    # the hierarchy, so this proof intentionally uses no SVF guidance.
    test -s dc/groq_lpu_imem.svf
    sha256sum dc/groq_lpu_imem.svf >> inputs.sha256
  fi
  cat "$gate" "$shim" > "$FM_GATE_NETLIST"
  sha256sum "$gate" "$FM_GATE_NETLIST" >>inputs.sha256
  source "$flow/fm_local.sh"
  if grep '^Error:' fm.log; then exit 1; fi
  grep "^FM_EQUIV_PASS top=$FM_TOP mode=$kind" fm.log
  grep '^Verification SUCCEEDED' fm.log
  grep 'Passing compare points' fm.log
  grep '^No unmatched points' fm/unmatched.rpt
  sha256sum --quiet -c inputs.sha256
); done
