#!/usr/bin/env bash
# Compare one real INT8 column with two accumulator implementations.
# Standalone OpenSTA, no interconnect. Never use this as a chip constraint.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh output directory}")
mkdir "$out"
cd "$out"
export ASAP7_PDK
flow="$REPO/synth/dc_fm_openroad"
probe="$REPO/formal/mxm_column_probe.sv"
lib="$ASAP7_PDK/lib_unpacked/asap7_rvt_tt_comb.lib"
seq="$ASAP7_PDK/lib_unpacked/asap7sc7p5t_SEQ_RVT_TT_nldm_220123.lib"
sha256sum "$probe" "$REPO/rtl/groq_mxm_slice.sv" "$seq" "$lib" "$flow/asap7_dff_map_R.v" > inputs.sha256
taskset -c "$OR_CPUS" yosys -m slang -p "
  read_slang --top check_acc_add $probe
  prep -top check_acc_add -flatten
  sat -verify -prove diff 0" > check.log
grep 'SAT proof finished - no model found: SUCCESS' check.log
for split in 0 1; do (
  mkdir "$split"
  cd "$split"
  taskset -c "$OR_CPUS" yosys -m slang -q -l yosys.log -p "
    read_slang --single-unit --keep-hierarchy -DSYNTHESIS -I$REPO/rtl --top mxm_column_probe -G SPLIT=$split $REPO/rtl/groq_pkg.sv $REPO/rtl/groq_mxm_slice.sv $probe
    hierarchy -check -top mxm_column_probe
    synth -top mxm_column_probe -noabc
    dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01
    techmap -map $flow/asap7_dff_map_R.v
    opt
    abc -liberty $lib -D 1200
    flatten
    setundef -zero
    clean -purge
    stat -liberty $seq -liberty $lib
    write_verilog -noattr mapped.v"
  PRODUCTS=$(awk '$1=="DFFHQNx1_ASAP7_75t_R"{print $2}' mapped.v)
  export PRODUCTS
  taskset -c "$OR_CPUS" sta -no_init -exit "$flow/mxm_column_probe.tcl" >sta.log 2>&1
  echo "SPLIT=$split"
  grep 'Chip area' yosys.log
  for corner in tt ss; do
    grep -qx "Corner: $corner" "$corner.rpt"
    grep -qx 'Path Group: core' "$corner.rpt"
    grep -q '^Endpoint: .*rising edge-triggered flip-flop' "$corner.rpt"
    grep -E '^(Startpoint:|Endpoint:|Corner:)|slack \(' "$corner.rpt"
  done
); done
sha256sum -c inputs.sha256
