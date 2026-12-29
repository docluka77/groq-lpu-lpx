#!/usr/bin/env bash
# Diagnostic branch from the saved propagated-clock database. Do not
# attribute changes from a failed repair_timing session to this branch.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
base=$(realpath "${1:?native_params checkpoint directory}")
work=$(realpath -m "${2:?new diagnostic directory}")
cd "$REPO"
test ! -e "$work"
sha256sum --quiet -c "$base/inputs.sha256"
for f in post_cts.odb post_cts.sdc groq_native_params_mapped.v; do test -s "$base/$f"; done
grep -q '^ASAP7_SRAM_FLOORPLAN macros=80 ' "$base/openroad.log"
grep -q '^=== OR_POST_CTS_CHECKPOINT top=groq_native_params .* period_ps=2000.0 ' "$base/openroad.log"
paired=${OR_CFG_PAIRED:-0}
if grep -qx NATIVE_CFG_PAIRED "$base/openroad.log";then
    test "$paired" == 1
    sha256sum --quiet -c "$base/flow.sha256"
else
    test "$paired" == 0
fi
mkdir "$work"
cp "$base/groq_native_params_mapped.v" "$work/"
if [[ -e "$base/extraction.json" ]]; then
  (cd "$base"; sha256sum --quiet -c copied.sha256)
  awk '/^ASAP7_TIES /{nodes++; n+=$NF} END{exit (nodes!=24 || n!=560)}' "$base/openroad.log"
  cp "$base/extraction.json" "$work/"
fi
sha256sum "$base"/post_cts.{odb,sdc} "$base/groq_native_params_mapped.v" > "$work/base.sha256"
cat >"$work/checkpoint.tcl" <<'TCL'
set_thread_count 1
set pdk /asap7
set top groq_native_params
set tech asap7
set work /work
set period 2.00
define_corners tt ss
foreach corner {tt ss} {
    foreach family {AO INVBUF OA SEQ SIMPLE} {
        set files [glob $pdk/lib_unpacked/asap7sc7p5t_${family}_RVT_[string toupper $corner]_nldm_*.lib]
        if {[llength $files]!=1} {error "ambiguous $family/$corner library"}
        read_liberty -corner $corner [lindex $files 0]
    }
    set suffix [expr {$corner eq "tt" ? "" : "_ss"}]
    read_liberty -corner $corner $pdk/lib_unpacked/fakeram7_2048x39${suffix}.lib
}
read_db /base/post_cts.odb
source $pdk/setRC.tcl
read_sdc /base/post_cts.sdc
set_propagated_clock [all_clocks]
set block [ord::get_db_block]
if {[$block getName] ne $top} {error "unexpected checkpoint top"}
set area [$block getDieArea]
set side [expr {double([$area dx])/[$block getDbUnitsPerMicron]}]
set height [expr {double([$area dy])/[$block getDbUnitsPerMicron]}]
set count 0
foreach inst [$block getInsts] {
    if {[[$inst getMaster] getName] eq "fakeram7_2048x39"} {incr count}
}
if {$count!=80} {error "macro count changed"}
puts "ASAP7_SRAM_FLOORPLAN macros=$count die_w=$side die_h=$height"
if {$::env(OR_CFG_PAIRED) eq "1"} {
    source /repo/synth/dc_fm_openroad/native_cfg_repair.tcl
} else {
    if {[file exists /work/extraction.json]} {
        # The hierarchical flow already materializes each literal before placement.
        puts "NATIVE_CHECKPOINT post_cts with hierarchical ties, no setup or hold repair"
    } else {
        puts "NATIVE_CHECKPOINT post_cts with literal ties, no setup or hold repair"
        source /repo/synth/dc_fm_openroad/asap7_literal_ties.tcl
        materialize_asap7_ties 1
        detailed_placement
    }
    set_routing_layers -signal M2-M7 -clock M4-M7
    set_global_routing_layer_adjustment M2-M7 0.25
    check_placement
    estimate_parasitics -placement
    report_worst_slack -max -digits 4
    report_worst_slack -min -digits 4
}
global_route -guide_file /work/route.guide -congestion_iterations 40 -allow_congestion -verbose
estimate_parasitics -global_routing
TCL
# Use the same timing, electrical and coverage reports as the main flow.
sed -n '/^puts "=== OR_METRICS_BEGIN/,$p' "$REPO/synth/dc_fm_openroad/openroad_pr.tcl" >>"$work/checkpoint.tcl"
if [[ $paired == 1 ]];then
  sha256sum "$REPO/synth/dc_fm_openroad/native_cfg_repair.tcl" "$work/checkpoint.tcl" >>"$work/base.sha256"
fi
docker run --rm --network none --cpuset-cpus="${OR_CPUS%%,*}" --memory=14g --memory-swap=14g \
  --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$ASAP7_PDK:/asap7:ro" \
  -v "$REPO:/repo:ro" -v "$base:/base:ro" -v "$work:/work" -e HOME=/work -e TMPDIR=/work \
  -e OR_CFG_PAIRED="$paired" -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 ubuntu:22.04 bash -lc \
  'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /work/checkpoint.tcl' \
  > "$work/openroad.log" 2>&1
sha256sum --quiet -c "$work/base.sha256"
grep '^OPENROAD_DONE top=groq_native_params tech=asap7' "$work/openroad.log"
python3 -B "$REPO/synth/dc_fm_openroad/native_bank_grt.py" "$work" "$ASAP7_PDK" > "$work/measurements.json"
if [[ $paired == 1 ]];then
  python3 -B - "$work/measurements.json" <<'PYCHECK'
import json, sys
d = json.load(open(sys.argv[1]))
expected = {"tt_setup", "tt_hold", "ss_setup", "ss_hold"}
if not (d["macros"] == 80 and d["period_ns"] == 2.0 and d["overflow"] == [0, 0, 0]
        and d["electrical"] == {"max slew": 0, "max capacitance": 0}
        and d["tie_audit"] == {"constant_padding_inputs": 560, "direct_tielo_drivers": 560,
                               "unconstrained_reported": 560, "other_unconstrained": 0}
        and set(d["paths"]) == expected
        and all(x["slack_ps"] > 0 and x["status"] == "MET" and x["nonpositive_paths"] == 0
                for x in d["paths"].values())):
    sys.exit("CFG global routing checks failed")
print("NATIVE_CFG_GRT_PASS")
PYCHECK
fi
cp "$work/measurements.json" "$work/route.json"
