#!/usr/bin/env bash
# Block-level PC fanout experiment. Neither STA run includes interconnect.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh IMEM timing directory}")
flow="$REPO/synth/dc_fm_openroad"
mkdir "$out"
cd "$out"
ref=85e3894b28442aef0f9022a5306a313621afb894
git -C "$REPO" show "$ref:rtl/groq_lpu_imem.sv" > original.sv
git -C "$REPO" show "$ref:rtl/groq_pkg.sv" | cmp "$REPO/rtl/groq_pkg.sv" -
export ASAP7_PDK
lib="$ASAP7_PDK/lib_unpacked/asap7_rvt_tt_comb.lib"
seq="$ASAP7_PDK/lib_unpacked/asap7sc7p5t_SEQ_RVT_TT_nldm_220123.lib"
sha256sum "$REPO"/rtl/{groq_pkg,groq_lpu_imem}.sv original.sv "$lib" \
    "$ASAP7_PDK"/lib_unpacked/*_RVT_{TT,SS}_nldm*.lib \
    "$flow"/{imem_fetch_probe.tcl,asap7_dff_map_R.v,run_imem_timing.sh} >inputs.sha256
hostname
date -u
echo "CPUs $OR_CPUS"
yosys -V
sta -version
for variant in original candidate; do (
  mkdir "$variant"
  cd "$variant"
  src="$out/original.sv"
  if [[ $variant == candidate ]]; then src="$REPO/rtl/groq_lpu_imem.sv"; fi
  echo "IMEM $variant"
  taskset -c "$OR_CPUS" yosys -m slang -q -l yosys.log -p "
    read_slang --single-unit --keep-hierarchy -DSYNTHESIS -I$REPO/rtl --top groq_lpu_imem -G P_DEPTH=8 $REPO/rtl/groq_pkg.sv $src
    hierarchy -check -top groq_lpu_imem
    synth -top groq_lpu_imem -noabc
    dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01
    techmap -map $flow/asap7_dff_map_R.v
    opt
    abc -liberty $lib -D 1200
    flatten
    setundef -zero
    clean -purge
    stat -liberty $seq -liberty $lib
    write_verilog -noattr mapped.v"
  grep 'Chip area for module' yosys.log
  test "$(grep -c '^  DFFASRHQNx1_ASAP7_75t_R ' mapped.v)" = 9216
  sha256sum mapped.v >mapped.sha256
  taskset -c "$OR_CPUS" sta -no_init -exit "$flow/imem_fetch_probe.tcl" >sta.log 2>&1
  if grep '^Error:' sta.log; then exit 1; fi
  for c in tt ss; do
    for scope in all pc98 pc101; do
      rpt="${c}_${scope}.rpt"
      grep -qx "Corner: $c" "$rpt"
      grep -qx 'Path Type: max' "$rpt"
      grep -qx 'Path Group: core' "$rpt"
      grep -q '^Startpoint: pc_slice_i\[' "$rpt"
      if [[ $scope != all ]]; then grep -qF "Startpoint: pc_slice_i[${scope#pc}]" "$rpt"; fi
      grep -q '^Endpoint: bundle_o\[' "$rpt"
      echo "$c $scope $(grep 'slack (' "$rpt")"
    done
  done
); done
sha256sum --quiet -c inputs.sha256
echo 'IMEM_TIMING_REPORTS_COMPLETE'
