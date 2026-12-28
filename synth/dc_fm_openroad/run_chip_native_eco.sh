#!/usr/bin/env bash
# Run a directed ECO on a native chip checkpoint. Keep original and ECO
# inputs separate, with a new dual-corner global route for each result.
set -euo pipefail
flow=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$flow/flow_env.sh"
mode=${1:?reset | delay | trim | leaf | polish | shorten | focus}
orig=$(realpath -e "${2:?native GRT directory}")
base=$(realpath -e "${3:?previous checkpoint directory (GRT for reset)}")
out=$(realpath -m "${4:?new ECO directory}")
[[ $orig != *[!a-zA-Z0-9_./-]* && $base != *[!a-zA-Z0-9_./-]* ]]
export OR_ASAP7_PDK="$ASAP7_PDK" OR_FLOW_DIR="$flow" OR_THREADS=1
export OR_TECH=asap7 OR_TOP=groq_lpu_chip_top OR_PERIOD_NS=1.20 OR_OUT="$out"
unset OR_CHIP_MAP_STA
mkdir "$out"
cd "$out"
mkdir scratch
export TMPDIR="$out/scratch" TMP="$out/scratch" TEMP="$out/scratch"
{ date -u; hostname; taskset -pc $$; echo "OR_CPUS=$OR_CPUS"; openroad -version; uptime; free -h; } >host.log
(cd "$orig" && sha256sum --quiet -c products.sha256 && sha256sum --quiet -c inputs.sha256)
net=$(awk 'NR==1 {print $2}' "$orig/inputs.sha256")
pr="$orig/route/run.tcl"
grep -Fxq 'set_routing_layers -signal M2-M9 -clock M4-M9' "$pr"
grep -Fxq 'set_global_routing_layer_adjustment M2-M9 0.25' "$pr"
grep -Fxq 'write_db $work/global.odb' "$pr"
sha256sum "$orig"/{inputs,products}.sha256 "$pr" "$net" "$flow"/{run_chip_native_eco.sh,asap7_chip_*.tcl,asap7_mxm_holds.tcl,chip_reset_signature.py,check_chip_delay.py,check_reset_tree.py,check_chip_grt.py,chip_io.py} >inputs.sha256
# Post-route queries reuse the exact mapped cell IDs. Check them against
# the actual full-chip propagated core WNS, including its start and end.
python3 -B "$flow/probe_routed_dot.py" emit "$net" directed
sha256sum "$flow"/{probe_routed_dot.py,probe_dot_dma.py,group_chip_slacks.py} directed/{selection.json,probe.tcl} >>inputs.sha256
prior=0
case "$mode" in
    reset)
        test "$base" = "$orig"
        export OR_CTS_DIR="$orig/cts"
        ckpt=post_cts
        before="$orig/route/routed_netlist.v"
        python3 -B "$flow/chip_reset_signature.py" "$before" >signature.tcl
        cat signature.tcl "$flow/asap7_chip_reset_tree.tcl" >edit.tcl
        result=reset
        ;;
    shorten|focus)
        (cd "$base" && sha256sum --quiet -c products.sha256)
        cmp <(head -3 "$base/inputs.sha256") <(head -3 inputs.sha256)
        prior=$(awk '/^(DELAY|LEAF)_STRUCTURAL_MATCH / {print $2}' "$base/structural.log")
        [[ $prior =~ ^[1-9][0-9]*$ ]]
        sha256sum "$base"/{structural.log,products.sha256} >>inputs.sha256
        export OR_CTS_DIR="$base"
        ckpt=delay
        before="$base/routed_netlist.v"
        guard=310.0
        selector=emit
        if [[ $mode == focus ]]; then
            selector=focus
            guard=320.0
        fi
        python3 -B "$flow/chip_dot_shorten.py" "$selector" "$base/directed" available.tcl
        sha256sum available.tcl "$base"/directed/{tt,ss}_{stream,wt86}_min.rpt \
            "$flow"/{chip_dot_shorten.py,asap7_dot_shorten.tcl} >>inputs.sha256
        if [[ $mode == focus ]]; then
            sha256sum "$base"/directed/{tt,ss}_wt{84,85,87}_min.rpt >>inputs.sha256
        fi
        sed -e "s|/base/|$base/|g" -e 's|/work/|./|g' "$flow/asap7_chip_drive.tcl" >drive.tcl
        sha256sum "$base"/{limits,transition_watch}.rpt drive.tcl >>inputs.sha256
        sed '/^# Divide the long first-level reset wires/,$d' "$flow/asap7_chip_delay.tcl" >edit.tcl
        echo "set serial $prior" >>edit.tcl
        echo "set trim_guard $guard" >>edit.tcl
        echo "source ./drive.tcl" >>edit.tcl
        cat "$flow/asap7_dot_shorten.tcl" >>edit.tcl
        result=delay
        ;;
    delay|trim|leaf|polish)
        (cd "$base" && sha256sum --quiet -c products.sha256)
        cmp <(head -3 "$base/inputs.sha256") <(head -3 inputs.sha256)
        export OR_CTS_DIR="$base"
        before="$base/routed_netlist.v"
        sha256sum "$base"/{structural.log,products.sha256,limits.rpt,transition_watch.rpt,{tt,ss}_{min_nonpositive,min_alternates}.rpt} >>inputs.sha256
        sed -e "s|/base/|$base/|g" -e 's|/work/|./|g' "$flow/asap7_chip_drive.tcl" >drive.tcl
        if [[ $mode == delay ]]; then
            ckpt=reset
            grep -q '^RESET_STRUCTURAL_MATCH ' "$base/structural.log"
            sed "s|/base/|$base/|g" "$flow/asap7_mxm_holds.tcl" >holds.tcl
            echo 'set mx_fix 1' >edit.tcl
            cat "$flow/asap7_chip_delay.tcl" >>edit.tcl
            sha256sum holds.tcl >>inputs.sha256
        else
            ckpt=delay
            prior=$(awk '/^(DELAY|LEAF)_STRUCTURAL_MATCH /{print $2}' "$base/structural.log")
            [[ $prior =~ ^[1-9][0-9]*$ ]]
            sed '/^# Divide the long first-level reset wires/,$d' "$flow/asap7_chip_delay.tcl" >edit.tcl
            echo "set serial $prior" >>edit.tcl
            # Keep the existing branch procedure and endpoint insertion.
            if [[ $mode == leaf ]]; then
                sha256sum "$flow"/{asap7_chip_leaf.tcl,check_chip_leaf.py} >>inputs.sha256
                cat "$flow/asap7_chip_leaf.tcl" >>edit.tcl
                sed '/^set pins {}/,$d;s/trim_guard 275.0/trim_guard 310.0/' "$flow/asap7_chip_trim.tcl" >>edit.tcl
                sed 's/if {\$slack>3.0}/if {$slack>20.0}/' "$flow/asap7_chip_trim_sources.tcl" >>edit.tcl
            else
                guard=275.0
                if [[ $mode == polish ]]; then guard=320.0; fi
                sed '/^set pins {}/,$d' "$flow/asap7_chip_trim.tcl" | sed "s/trim_guard 275.0/trim_guard $guard/" >>edit.tcl
                cat "$flow/asap7_chip_trim_sources.tcl" >>edit.tcl
            fi
            sed -n '/^dict for {name n} \$pins/,$p' "$flow/asap7_chip_trim.tcl" >>edit.tcl
        fi
        sha256sum drive.tcl >>inputs.sha256
        result=delay
        ;;
    *) exit 64 ;;
esac
{
    sed '/^check_placement$/,$d' "$pr" | sed "s/post_cts[.]/$ckpt./g"
    sed -e 's|/work/|./|g' -e "s|/base/|$base/|g" edit.tcl
    sed -n '/^check_placement$/,/^puts "OPENROAD_DONE/{ /^puts "OPENROAD_DONE/!p; }' "$pr"
    cat <<'TCL'
foreach corner {tt ss} {
    report_checks -corner $corner -path_delay min -group_count 100000 -endpoint_count 8 -unique_paths_to_endpoint -slack_max 20 -format summary -no_line_splits -digits 4 > $work/${corner}_min_alternates.rpt
}
cd $work/directed
source probe.tcl
foreach corner {tt ss} {
    report_checks -from $stream -corner $corner -path_delay min -group_count 40000 -endpoint_count 320 -unique_paths_to_endpoint -format summary -no_line_splits -digits 4 > ${corner}_stream_min.rpt
    # The shared capture limit can hide the specific worst setup launch.
    foreach i {84 85 86 87} {
        set launch [get_ports [format {dot_wt_stream_i[%d]} $i]]
        if {[llength $launch] != 1} {error "Missing weight bit $i"}
        report_checks -from $launch -corner $corner -path_delay min -group_count 1 -format summary -no_line_splits -digits 4 > ${corner}_wt${i}_min.rpt
    }
}
cd $work
# Tighter transition watch is diagnostic only, after all normal exports.
set_max_transition 260 [current_design]
report_check_types -max_slew -violators -digits 4 -no_line_splits > $work/transition_watch.rpt
puts "OPENROAD_DONE top=$top tech=$tech"
exit
TCL
} >run.tcl
test "$(grep -c '^global_route ' run.tcl)" = 1
grep -Fxq 'write_sdc $work/global.sdc' run.tcl
sha256sum "$before" "$OR_CTS_DIR/$ckpt".{odb,sdc} edit.tcl run.tcl >>inputs.sha256
sha256sum --quiet -c inputs.sha256
/usr/bin/time -v -o time.log taskset -c "$OR_CPUS" openroad -no_init -exit run.tcl >openroad.log 2>&1
grep -Fxq 'OPENROAD_DONE top=groq_lpu_chip_top tech=asap7' openroad.log
sha256sum --quiet -c inputs.sha256
if [[ $mode == reset ]]; then
    python3 -B "$flow/chip_reset_signature.py" "$before" routed_netlist.v | tee structural.log
elif [[ $mode == shorten || $mode == focus ]]; then
    removed=$(sed -n 's/^SHORTEN_DONE .* removed=\([0-9]*\)$/\1/p' openroad.log)
    [[ $removed =~ ^[1-9][0-9]*$ ]]
    added=$(sed -n 's/^DRIVE_ECO .* inserted=\([0-9]*\)$/\1/p' openroad.log)
    [[ $added =~ ^[0-9]+$ ]]
    python3 -B "$flow/chip_dot_shorten.py" compare "$before" routed_netlist.v "$prior" "$((prior+added-removed))" | tee structural.log
else
    n=$(sed -n 's/^HOLD_ECO .* new_buffers=\([0-9]*\)$/\1/p' openroad.log)
    [[ $n =~ ^[1-9][0-9]*$ ]]
    if [[ $mode == leaf ]]; then
        python3 -B "$flow/check_chip_leaf.py" "$before" routed_netlist.v "$prior" "$n" | tee structural.log
    else
        python3 -B "$flow/check_chip_delay.py" "$before" routed_netlist.v "$n" --prior "$prior" | tee structural.log
    fi
fi
rc=0
python3 -B "$flow/check_chip_grt.py" openroad.log global.sdc >metrics.json || rc=$?
test -s metrics.json
grep -Fxq DOT_DMA_DONE openroad.log
python3 -B "$flow/probe_routed_dot.py" collect metrics.json directed
sha256sum directed/{paths.json,*.rpt} inputs.sha256 "$result".{sdc,odb} *.rpt *.log metrics.json global.{odb,sdc} route.guide routed_netlist.v >products.sha256
exit "$rc"
