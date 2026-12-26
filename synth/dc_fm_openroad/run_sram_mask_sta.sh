#!/usr/bin/env bash
# Use TT only. Some historical *_ss.lib files just rename the TT library.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
export ASAP7_PDK
lib="$ASAP7_PDK/lib_unpacked"
probe=$(realpath -e "${1:?completed run_sram_mask.sh output}")
out=$(realpath -m "${2:?fresh TT output directory}")
(cd "$probe" && grep -qx SRAM_MASK_PASS result && sha256sum --quiet -c inputs.sha256 outputs.sha256)
# The probe already elaborated the slice. Legacy probes had only the stream port.
host=0
if [[ -e $probe/host_port ]]; then
    grep -Eq '^[0-9a-f]{64}  host_port$' "$probe/outputs.sha256" || {
        echo "Unverified host_port in $probe" >&2
        exit 1
    }
    host=$(<"$probe/host_port")
fi
if [[ ! $host =~ ^[01]$ || ${GROQ_MEM_HOST_WRITE_PORT-$host} != "$host" ]]; then
    echo "Invalid or mismatched HOST_WRITE_PORT in $probe" >&2
    exit 2
fi
export GROQ_MEM_HOST_WRITE_PORT="$host"
host_targets=()
if ((host)); then host_targets=(host_wr_en host_wr_bank host_wr_addr host_wr_data); fi
mkdir "$out"
cd "$out"
printf '%s\n' "$host" >host_port
comb="$lib/asap7_rvt_tt_comb.lib"
seq="$lib/asap7sc7p5t_SEQ_RVT_TT_nldm_220123.lib"
ram="$lib/fakeram7_2048x39.lib"
sha256sum "$out/host_port" "$probe"/{slice0.v,slice1.v,bb.sv,outputs.sha256} "$flow"/{asap7_dff_map_R.v,sram_mask_sta.tcl} \
    "$lib"/*_RVT_TT_nldm*.lib "$comb" "$ram" >inputs.sha256
hostname
date -u
echo "PID $$ CPUs $OR_CPUS HOST_WRITE_PORT=$host"
yosys -V
sta -version
if [[ -f $lib/fakeram7_2048x39_ss.lib ]]; then
    slow="$lib/fakeram7_2048x39_ss.lib"
    sha256sum "$slow" >>inputs.sha256
    if cmp -s <(sed '1s/^library(fakeram7_2048x39_ss)/library(fakeram7_2048x39)/' "$slow") "$ram"; then
        echo "SRAM_SS_IDENTICAL_TO_TT_AFTER_RENAME"
    fi
fi
for compact in 0 1; do
    mkdir "$out/$compact"
    cd "$out/$compact"
    expected=72
    if ((compact)); then expected=16; fi
    taskset -c "$OR_CPUS" yosys -m slang -q -l yosys.log -p "
      read_verilog -sv $probe/bb.sv $probe/slice$compact.v;
      hierarchy -check -top groq_mem_slice;
      synth -top groq_mem_slice -flatten -noabc;
      dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01;
      techmap -map $flow/asap7_dff_map_R.v;
      opt;
      abc -liberty $comb -D 1200;
      flatten; setundef -zero; clean -purge;
      select -assert-count $expected t:fakeram7_2048x39;
      stat -liberty $seq -liberty $comb -liberty $ram;
      write_verilog -noattr mapped.v" >synthesis.log 2>&1
    sha256sum mapped.v >mapped.sha256
    echo "compact=$compact"
    grep -E 'Chip area for module|[0-9] +fakeram7_2048x39$' yosys.log |tail -2
    taskset -c "$OR_CPUS" sta -no_init -exit "$flow/sram_mask_sta.tcl" >sta.log 2>&1
    if grep '^Error:' sta.log; then exit 1; fi
    grep -x "SRAM_INSTANCES $expected" sta.log
    grep -Eq '^ +time 1ps$' sta.log
    grep -Eq '^ +capacitance 1fF$' sta.log
    grep -q '^Startpoint: .*gen_asap7_' tt_from_ram.rpt
    grep -q '^Endpoint: .*gen_asap7_' tt_into_ram.rpt
    for target in "${host_targets[@]}"; do
        grep -Eq "^Startpoint: ${target}(\[|[[:space:]]|$)" "tt_$target.rpt"
        grep -q '^Endpoint: .*gen_asap7_' "tt_$target.rpt"
    done
    for target in all mbist_en stream_in_bwe_n stream_in_data into_ram from_ram "${host_targets[@]}"; do
        grep -qx 'Path Type: max' "tt_$target.rpt"
        grep -qx 'Path Group: core' "tt_$target.rpt"
        grep -q 'slack (' "tt_$target.rpt"
    done
    grep -E 'slack \(' tt_*.rpt
    sha256sum --quiet -c mapped.sha256
done
sha256sum --quiet -c "$out/inputs.sha256"
echo SRAM_MASK_TT_COMPLETE
