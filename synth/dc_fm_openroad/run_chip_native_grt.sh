#!/usr/bin/env bash
# Native single-threaded counterpart to chip_map + fullchip + m9route.
# Reuse the actual floorplan, SDC, dual-corner setup and reporting routines.
set -euo pipefail
flow=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$flow/flow_env.sh"
net=$(realpath -e "${1:?full-chip mapped Verilog}")
out=$(realpath -m "${2:?new experiment directory}")
export OR_NETLIST="$net" OR_ASAP7_PDK="$ASAP7_PDK" OR_FLOW_DIR="$flow" OR_THREADS=1
export OR_TECH=asap7 OR_TOP=groq_lpu_chip_top OR_PERIOD_NS=1.20 OR_UTIL=0.45
export OR_STABLE_GPL=1 OR_SRAM_MACROS=0 OR_REPAIR_TNS=0 OR_REPAIR_HOLD=0
unset OR_CHIP_MAP_STA
test -s "$net"
mkdir "$out"
cd "$out"
mkdir cts route scratch
export TMPDIR="$out/scratch" TMP="$out/scratch" TEMP="$out/scratch"
{ date -u; hostname; taskset -pc $$; echo "OR_CPUS=$OR_CPUS"; openroad -version; uptime; free -h; } >host.log
pr="$flow/openroad_pr.tcl"
hold="$flow/asap7_chip_hold.tcl"
sha256sum "$net" "$pr" "$hold" "$flow"/{run_chip_native_grt.sh,asap7_literal_ties.tcl,check_chip_grt.py,chip_io.py} \
  "$ASAP7_PDK"/{lef/asap7*.lef,setRC.tcl,openRoad/make_tracks.tcl,lib_unpacked/asap7sc7p5t_*_RVT_{TT,SS}_nldm_*.lib} >inputs.sha256
# Stop after writing the propagated checkpoint. Release the placer before GRT.
test "$(grep -c '^        write_db \$work/post_cts.odb' "$pr")" -ge 1
sed '/^        write_db \$work\/post_cts.odb$/a\
        if {$tech eq "asap7" && $top eq "groq_lpu_chip_top"} { puts "CHIP_CTS_SAVED"; exit }
' "$pr" >cts/run.tcl
grep -Fq CHIP_CTS_SAVED cts/run.tcl
export OR_CTS_DIR="$out/cts"
{
    echo 'set_thread_count 1'
    sed '/^puts "CHIP_ECO stage=before_hold"/,$d' "$hold" | sed \
      -e 's| /asap7| $::env(OR_ASAP7_PDK)|g' -e 's|/base/|$::env(OR_CTS_DIR)/|g' \
      -e 's|set work /work|set work $::env(OR_OUT)|' -e 's/M2-M7/M2-M9/g; s/M4-M7/M4-M9/g'
    cat <<'TCL'
set top groq_lpu_chip_top
set tech asap7
set period 1.20
set block [ord::get_db_block]
if {[$block getName] ne $top} {error "Unexpected checkpoint"}
set side [expr {double([[$block getDieArea] dx])/[$block getDbUnitsPerMicron]}]
check_placement
global_route -guide_file $work/route.guide -congestion_iterations 15 -allow_congestion -verbose
estimate_parasitics -global_routing
TCL
    sed -n '/^puts "=== OR_METRICS_BEGIN/,/^puts "OPENROAD_DONE/{ /^puts "OPENROAD_DONE/!p; }' "$pr"
    cat <<'TCL'
foreach corner {tt ss} {
    foreach delay {max min} {
        report_checks -corner $corner -path_delay $delay -group_count 100000 -slack_max 0.0 -format summary -digits 4 > $work/${corner}_${delay}_nonpositive.rpt
    }
    report_check_types -corner $corner -max_slew -max_capacitance -violators -digits 4 > $work/limits_$corner.rpt
}
puts "OPENROAD_DONE top=$top tech=$tech"
exit
TCL
} >route/run.tcl
grep -Fxq 'set_routing_layers -signal M2-M9 -clock M4-M9' route/run.tcl
grep -Fxq 'set_global_routing_layer_adjustment M2-M9 0.25' route/run.tcl
grep -Fxq 'write_db $work/global.odb' route/run.tcl
sha256sum {cts,route}/run.tcl >>inputs.sha256
for stage in cts route; do
    sha256sum --quiet -c inputs.sha256
    export OR_OUT="$out/$stage"
    echo "BEGIN $stage $(date -u)"
    { date -u; uptime; free -h; } >>host.log
    /usr/bin/time -v -o "$stage/time.log" taskset -c "$OR_CPUS" openroad -no_init -exit "$stage/run.tcl" >"$stage/openroad.log" 2>&1
    if [[ $stage == cts ]]; then
        grep -Fxq CHIP_CTS_SAVED cts/openroad.log
        sha256sum cts/post_cts.{sdc,odb} >>inputs.sha256
    else
        grep -Fxq 'OPENROAD_DONE top=groq_lpu_chip_top tech=asap7' route/openroad.log
    fi
    echo "END $stage $(date -u)"
done
sha256sum --quiet -c inputs.sha256
sha256sum inputs.sha256 host.log {cts,route}/{time,openroad}.log route/{global.sdc,global.odb,route.guide,routed_netlist.v,*.rpt} >products.sha256
# Preserve the audit exit code. Negative slack is not closure.
python3 -B "$flow/check_chip_grt.py" route/openroad.log route/global.sdc >metrics.json
