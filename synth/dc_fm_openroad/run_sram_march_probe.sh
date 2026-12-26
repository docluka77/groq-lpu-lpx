#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
root=$(realpath -m "${1:?fresh SRAM probe directory}")
mkdir "$root"
cd "$root"
mkdir original candidate
ref=${SRAM_PROBE_REF:-164467dd8c56d53d5c665841adfaaf8c1544f906}
ref=$(git -C "$REPO" rev-parse --verify --end-of-options "$ref^{commit}")
printf "%s\n" "$ref" >reference.commit
rtl=sram_ip/groq_sram_macro_sp.sv
git -C "$REPO" show "$ref:$rtl" >original/groq_sram_macro_sp.sv
cp "$REPO/$rtl" candidate/groq_sram_macro_sp.sv
export ASAP7_PDK
sha256sum "$REPO/$rtl" "$flow"/{asap7_dff_map_R.v,sram_march_probe.tcl} \
    "$ASAP7_PDK"/lib_unpacked/{asap7_rvt_tt_comb.lib,*_RVT_{TT,SS}_nldm*.lib} >inputs.sha256
hostname
date -u
echo "CPUs $OR_CPUS"
yosys -V
sta -version
for src in "$root"/{original,candidate}/groq_sram_macro_sp.sv; do
    out=$(dirname "$src")
    cd "$out"
    echo "test $src"
    mkdir vcs
    (
        cd vcs
        tb="$REPO/uvm_tb/vcs/sram_row_control/tb.sv"
        sha256sum "$src" "$tb" >inputs.sha256
        taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps "$src" "$tb" -top tb_sram_row_control -o simv >build.log 2>&1
        taskset -c "$OR_CPUS" ./simv >run.log 2>&1
        grep '^SRAM_ROW_CONTROL_PASS ' run.log
        sha256sum --quiet -c inputs.sha256
    )
    if [[ "$src" == "$root/candidate/"* ]]; then
        mkdir pause
        (
            cd pause
            tb="$REPO/uvm_tb/vcs/sram_row_control/pause.sv"
            sha256sum "$src" "$tb" >inputs.sha256
            taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps "$src" "$tb" \
                -top tb_march_pause -o simv >build.log 2>&1
            taskset -c "$OR_CPUS" ./simv >sim.log 2>&1
            grep -x 'MARCH_PAUSE_PASS completed=162 injected=81 paused=160' sim.log
            sha256sum --quiet -c inputs.sha256
        )
    fi
    lib="$ASAP7_PDK/lib_unpacked/asap7_rvt_tt_comb.lib"
    seq="$ASAP7_PDK/lib_unpacked/asap7sc7p5t_SEQ_RVT_TT_nldm_220123.lib"
    # Keep the RTL token identical in both runs. Record the graph
    # presented to ABC so path-sensitive elaboration changes are visible.
    taskset -c "$OR_CPUS" yosys -m slang -q -l yosys.log -p "
      read_slang --threads 1 --single-unit --keep-hierarchy -DSYNTHESIS --top groq_sram_macro_sp -G ADDR_W=3 -G DEPTH=8 groq_sram_macro_sp.sv;
      hierarchy -check -top groq_sram_macro_sp;
      synth -top groq_sram_macro_sp -noabc;
      dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01;
      techmap -map $flow/asap7_dff_map_R.v;
      opt;
      write_rtlil before.il;
      abc -liberty $lib -D 1200;
      flatten; setundef -zero; clean -purge;
      stat -liberty $seq -liberty $lib;
      write_verilog -noattr mapped.v"
    grep -E 'Chip area|Number of cells:' yosys.log | tail -2
    sha256sum before.il mapped.v >mapped.sha256
    taskset -c "$OR_CPUS" sta -no_init -exit "$flow/sram_march_probe.tcl" >sta.log 2>&1
    if grep '^Error:' sta.log; then exit 1; fi
    for c in tt ss; do
        for scope in all mbist_en ce_n we_n addr wdata repair_addr; do
            report="${c}_${scope}.rpt"
            grep -qx "Corner: $c" "$report"
            grep -qx 'Path Type: max' "$report"
            grep -qx 'Path Group: core' "$report"
            grep -q 'slack (' "$report"
            if [[ $scope != all ]]; then grep -q "^Startpoint: $scope\( \|\[\)" "$report"; fi
        done
    done
    grep -E 'slack \(' *.rpt
done
cd "$root"
cmp candidate/groq_sram_macro_sp.sv "$REPO/$rtl"
sha256sum --quiet -c inputs.sha256
echo 'SRAM_MARCH_REPORTS_COMPLETE'
