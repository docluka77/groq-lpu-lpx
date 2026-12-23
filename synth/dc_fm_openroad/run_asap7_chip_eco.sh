#!/usr/bin/env bash
# Two separate single-threaded passes so STA and routing do not retain each
# other's working sets. Never write into the source checkpoint.
set -euo pipefail
flow=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$flow/flow_env.sh"
stage=${1:?Usage: repair|route|reset|delay|m9route|mxreset|mxfix|mxtrim|fanout|fantrim input_directory new_output_directory [mapped_netlist]}
prior=0
directed=0
case "$stage" in
    mxreset|mxfix|mxtrim|fanout|fantrim) directed=1 ;;
esac
base=$(realpath "${2:?Missing checkpoint directory}")
work=$(realpath -m "${3:?Missing fresh output directory}")
case "$stage" in
    repair) input=post_cts; memory=${OR_CHIP_MEMORY:-14g} ;;
    route) input=hold; memory=${OR_CHIP_MEMORY:-18g} ;;
    reset|m9route|mxreset) input=post_cts; memory=${OR_CHIP_MEMORY:-18g} ;;
    delay|mxfix) input=reset; memory=${OR_CHIP_MEMORY:-18g} ;;
    mxtrim|fanout) input=delay; memory=${OR_CHIP_MEMORY:-18g} ;;
    fantrim) input=fanout; memory=${OR_CHIP_MEMORY:-18g} ;;
    *) echo "Expected repair, route, reset, delay, m9route, mxreset, mxfix, mxtrim, fanout or fantrim" >&2; exit 1 ;;
esac
test -s "$base/$input.odb" && test -s "$base/$input.sdc" || exit 1
if [[ $stage == route ]]; then
    grep -qx HOLD_DONE "$base/openroad.log"
fi
if [[ $stage == fanout || $stage == fantrim ]]; then
    mapped=$(realpath "${4:?Expected the original mapped top netlist}")
fi
mkdir "$work"
cd "$work"
sha256sum "$base/$input".{odb,sdc} > inputs.sha256
if [[ $stage == repair ]]; then
    cp "$flow/asap7_chip_hold.tcl" run.tcl
else
    # Reuse the same corner setup and the same metrics as a fresh fullchip run.
    sed '/^puts "CHIP_ECO stage=before_hold"/,$d' "$flow/asap7_chip_hold.tcl" | sed "s|/base/post_cts\\.|/base/$input.|g" > run.tcl
    grep -Fxq "read_db /base/$input.odb" run.tcl
    # Replay exactly the placed and clocked design. Use the PDK's upper
    # two layers for both domains while preserving the 25% track reserve.
    # Subsequent ECOs inherit the layer choice from the completed route.
    if [[ $stage == m9route ]] || { [[ $directed == 1 ]] && grep -q '^M9 .*%' "$base/openroad.log"; }; then
        sed -i 's/M2-M7/M2-M9/g; s/M4-M7/M4-M9/g' run.tcl
        grep -qx 'set_routing_layers -signal M2-M9 -clock M4-M9' run.tcl
        grep -qx 'set_global_routing_layer_adjustment M2-M9 0.25' run.tcl
    fi
    if [[ $stage == m9route ]]; then
        grep -q '^=== OR_POST_CTS_CHECKPOINT top=groq_lpu_chip_top tech=asap7 ' "$base/openroad.log"
        sha256sum "$base/groq_lpu_chip_top_mapped.v" >> inputs.sha256
        for x in post_cts.odb post_cts.sdc groq_lpu_chip_top_mapped.v; do
            cp --reflink=auto "$base/$x" .
            cmp "$base/$x" "$x"
        done
    elif [[ $stage == mxreset ]]; then
        test -s "$base/routed_netlist.v"
        grep -qx 'OPENROAD_DONE top=groq_lpu_chip_top tech=asap7' "$base/openroad.log"
        sha256sum "$base/routed_netlist.v" >> inputs.sha256
        mapped="$base/groq_lpu_chip_top_mapped.v"
        sha256sum "$mapped" >> inputs.sha256
        python3 -B "$flow/chip_mxm_paths.py" --mapped "$mapped" > targets.tcl
        python3 -B "$flow/chip_reset_signature.py" "$base/routed_netlist.v" > reset_signature.tcl
        cat reset_signature.tcl "$flow/asap7_chip_reset_tree.tcl" >> run.tcl
    elif [[ $stage == reset ]]; then
        cat "$flow/asap7_chip_reset_tree.tcl" >> run.tcl
    elif [[ $stage == fanout ]]; then
        (cd "$base" && sha256sum --quiet -c products.sha256)
        grep -q '^DELAY_STRUCTURAL_MATCH ' "$base/structural.log"
        sha256sum "$mapped" "$base/routed_netlist.v" >> inputs.sha256
        python3 -B "$flow/chip_mxm_paths.py" --mapped "$mapped" > targets.tcl
        cmp targets.json "$base/targets.json"
        python3 -B "$flow/chip_fanout.py" "$mapped" "$base/routed_netlist.v" --manifest fanouts.tcl
        sed '/^# Divide the long first-level reset wires/,$d' "$flow/asap7_chip_delay.tcl" >> run.tcl
        cat "$flow/asap7_chip_fanout.tcl" >> run.tcl
    elif [[ $stage == fantrim ]]; then
        (cd "$base" && sha256sum --quiet -c products.sha256)
        if grep -q '^SPUR_STRUCTURAL_MATCH ' "$base/structural.log"; then
            prior=$(awk '/^SPUR_STRUCTURAL_MATCH /{print $2}' "$base/structural.log")
            [[ $prior =~ ^[1-9][0-9]*$ ]]
        else
            grep -q '^FANOUT_STRUCTURAL_MATCH ' "$base/structural.log"
        fi
        sha256sum "$mapped" "$base"/{routed_netlist.v,structural.log,limits.rpt,transition_watch.rpt} >> inputs.sha256
        python3 -B "$flow/chip_mxm_paths.py" --mapped "$mapped" > targets.tcl
        cmp targets.json "$base/targets.json"
        cp "$flow/asap7_chip_drive.tcl" drive.tcl
        sed '/^# Divide the long first-level reset wires/,$d' "$flow/asap7_chip_delay.tcl" >> run.tcl
        echo "set serial $prior" >> run.tcl
        cat >> run.tcl <<'TCL'
set fantrim 1
# Narrow follow-up passes to preserve the unaffected trees.
set trim_guard [expr {$serial == 0 ? 270.0 : 310.0}]
source /work/drive.tcl
puts "FANTRIM_DONE cumulative=$serial"
global_connect
detailed_placement
check_placement
write_db /work/fanout.odb
write_sdc /work/fanout.sdc
TCL
    elif [[ $stage == mxtrim ]]; then
        (cd "$base" && sha256sum --quiet -c products.sha256)
        prior=$(awk '/^DELAY_STRUCTURAL_MATCH /{print $2}' "$base/structural.log")
        [[ $prior =~ ^[1-9][0-9]*$ ]]
        sha256sum "$base"/{routed_netlist.v,structural.log,limits.rpt,transition_watch.rpt,{tt,ss}_min_nonpositive.rpt} >> inputs.sha256
        cp "$base"/targets.{json,tcl} .
        cp "$flow/asap7_chip_drive.tcl" drive.tcl
        sed '/^# Divide the long first-level reset wires/,$d' "$flow/asap7_chip_delay.tcl" >> run.tcl
        echo "set serial $prior" >> run.tcl
        cat "$flow/asap7_chip_trim.tcl" >> run.tcl
    elif [[ $stage == mxfix ]]; then
        grep -q '^RESET_STRUCTURAL_MATCH ' "$base/structural.log"
        (cd "$base" && sha256sum --quiet -c products.sha256)
        sha256sum "$base"/{tt,ss}_{min_nonpositive,min_alternates}.rpt "$base"/{limits,transition_watch}.rpt >> inputs.sha256
        cp "$base"/targets.{json,tcl} .
        cp "$flow/asap7_chip_drive.tcl" drive.tcl
        cp "$flow/asap7_mxm_holds.tcl" holds.tcl
        echo 'set mx_fix 1' >> run.tcl
        cat "$flow/asap7_chip_delay.tcl" >> run.tcl
    elif [[ $stage == delay ]]; then
        (cd "$base" && sha256sum -c - <<'CHECK'
8fea55faca183c0de0af9df4c1a34342efc06ee62b5a022dee68714aa30390cd  reset.odb
157b3b79603f2684831bf4c5029b8b307dfc7df28a4cbb22eeb119f42ee7dd49  ss_min_nonpositive.rpt
5edca8f1bb0f197a167025f5aa038d23ae98ca4179ee1a7355d074276846ee7d  tt_min_nonpositive.rpt
CHECK
        )
        cat "$flow/asap7_chip_delay.tcl" >> run.tcl
    fi
    if grep -q '^repair_timing' run.tcl; then exit 1; fi
    cat >> run.tcl <<'TCL'
set top groq_lpu_chip_top
set tech asap7
set period 1.20
set block [ord::get_db_block]
if {[$block getName] ne $top} {error "Unexpected design in checkpoint"}
set side [expr {double([[$block getDieArea] dx])/[$block getDbUnitsPerMicron]}]
puts "CHIP_ECO stage=reroute top=$top side=$side"
check_placement
global_route -guide_file $work/route.guide -congestion_iterations 15 -allow_congestion -verbose
estimate_parasitics -global_routing
TCL
    sed -n '/^puts "=== OR_METRICS_BEGIN/,/^puts "OPENROAD_DONE/{ /^puts "OPENROAD_DONE/!p; }' "$flow/openroad_pr.tcl" >> run.tcl
    cat >> run.tcl <<'TCL'
# Keep all nonpositive endpoint summaries for diagnosis.
foreach corner {tt ss} {
    foreach delay {max min} {
        report_checks -corner $corner -path_delay $delay -group_count 100000 -slack_max 0.0 -format summary -digits 4 > $work/${corner}_${delay}_nonpositive.rpt
    }
    report_checks -corner $corner -path_delay min -group_count 100000 -slack_max 40 -format summary -digits 4 > $work/${corner}_min_near.rpt
    report_check_types -corner $corner -max_slew -max_capacitance -violators -digits 4 > $work/limits_$corner.rpt
}
TCL
    if [[ $directed == 1 ]]; then
        cat >> run.tcl <<'TCL'
foreach corner {tt ss} {
    report_checks -corner $corner -path_delay min -group_count 100000 -endpoint_count 8 -unique_paths_to_endpoint -slack_max 20 -format summary -no_line_splits -digits 4 > $work/${corner}_min_alternates.rpt
}
source /work/targets.tcl
# A separate diagnostic after ALL production exports and STA reports.
# No checkpoint, gate, or official metric is computed with this tighter limit.
set_max_transition 260 [current_design]
report_check_types -max_slew -violators -digits 4 -no_line_splits > $work/transition_watch.rpt
TCL
    fi
    cat >> run.tcl <<'TCL'
puts "OPENROAD_DONE top=$top tech=$tech"
exit
TCL
    grep -q '^puts "=== OR_METRICS_END' run.tcl
fi
echo "stage=$stage cpuset=$OR_CPUS threads=1 memory=$memory"
docker run --rm --name "groq-$(basename "$work")" --network none --cpuset-cpus="$OR_CPUS" \
    --memory="$memory" --memory-swap="$memory" --user "$(id -u):$(id -g)" \
    -v "$PD_ROOT:/pd:ro" -v "$ASAP7_PDK:/asap7:ro" -v "$base:/base:ro" -v "$REPO:/repo:ro" -v "$work:/work" -w /work \
    -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 ubuntu:22.04 \
    bash -c 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && exec openroad -threads 1 -no_init -exit /work/run.tcl' > openroad.log 2>&1
if [[ $stage == repair ]]; then
    grep -qx HOLD_DONE openroad.log
    test -s hold.odb
    result=hold
else
    grep -qx 'OPENROAD_DONE top=groq_lpu_chip_top tech=asap7' openroad.log
    result=global
fi
# Ignore the timestamp header only.
cmp <(tail -n+5 "$base/$input.sdc") <(tail -n+5 "$result.sdc")
sha256sum "$result".{odb,sdc} openroad.log > products.sha256
if [[ $stage != repair ]]; then
    sha256sum routed_netlist.v >> products.sha256
    rc=0
    python3 -B "$flow/check_chip_grt.py" openroad.log global.sdc > metrics.json || rc=$?
    if [[ $stage == m9route ]]; then
        grep -q '^M9 .*%' openroad.log
        sha256sum post_cts.{odb,sdc} groq_lpu_chip_top_mapped.v >> products.sha256
    elif [[ $stage == mxreset ]]; then
        sha256sum reset.{odb,sdc} {tt,ss}_min_alternates.rpt {tt,ss}_{min,max}_nonpositive.rpt limits.rpt transition_watch.rpt >> products.sha256
        python3 -B "$flow/chip_reset_signature.py" "$base/routed_netlist.v" routed_netlist.v | tee structural.log
    elif [[ $stage == fanout ]]; then
        grep -q '^FANOUT_DONE roots=280 ' openroad.log
        cmp fanout_pre.v routed_netlist.v
        sha256sum fanout.{odb,sdc} fanouts.tcl {tt,ss}_{min,max}_nonpositive.rpt limits.rpt transition_watch.rpt >> products.sha256
        python3 -B "$flow/chip_fanout.py" "$mapped" "$base/routed_netlist.v" --after routed_netlist.v | tee structural.log
        python3 -B "$flow/chip_pc_paths.py" "$mapped" . > pc.json
    elif [[ $stage == fantrim ]]; then
        n=$(sed -n 's/^FANTRIM_DONE cumulative=\([0-9]*\)$/\1/p' openroad.log)
        [[ $n =~ ^[1-9][0-9]*$ ]]
        sha256sum fanout.{odb,sdc} {tt,ss}_{min,max}_nonpositive.rpt limits.rpt transition_watch.rpt >> products.sha256
        python3 -B "$flow/check_chip_delay.py" "$base/routed_netlist.v" routed_netlist.v "$n" --prior "$prior" --spur | tee structural.log
        python3 -B "$flow/chip_pc_paths.py" "$mapped" . > pc.json
    elif [[ $stage == mxfix || $stage == mxtrim ]]; then
        n=$(sed -n 's/^HOLD_ECO .* new_buffers=\([0-9]*\)$/\1/p' openroad.log)
        [[ $n =~ ^[0-9]+$ ]]
        sha256sum delay.{odb,sdc} {tt,ss}_min_alternates.rpt {tt,ss}_{min,max}_nonpositive.rpt limits.rpt transition_watch.rpt >> products.sha256
        python3 -B "$flow/check_chip_delay.py" "$base/routed_netlist.v" routed_netlist.v "$n" --prior "${prior:-0}" | tee structural.log
    elif [[ $stage == delay ]]; then
        python3 -B "$flow/check_chip_delay.py" "$base/routed_netlist.v" routed_netlist.v 38537 | tee structural.log
    fi
    if [[ $directed == 1 ]]; then
        grep -q '^MXM_PATHS products=8192 ' openroad.log
        python3 -B "$flow/chip_mxm_paths.py" --check . > mxm_paths.json
        sha256sum targets.{tcl,json} mxm_paths.json {tt,ss}_{mbist,icu,product,reduce}.rpt >> products.sha256
    fi
    echo "$rc" > timing.rc
    echo "Global-route timing/electrical gate rc=$rc"
    [[ $rc == 0 || $rc == 2 ]] || exit "$rc"
fi
