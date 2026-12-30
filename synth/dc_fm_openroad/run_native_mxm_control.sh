#!/usr/bin/env bash
# Route the exact post-CTS checkpoint without repair as a control.
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
src=$(realpath "$1")
out=$(realpath -m "$2")
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD" OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
(cd "$src";sha256sum --quiet -c sources.sha256)
cp "$src"/{mxm.v,mxm.tcl,post_cts.odb,post_cts.sdc} .
cat >control.tcl <<'TCL'
set_thread_count 2
set pdk /asap7
set top groq_native_mxm
set work /work
set period 2.00
set tech asap7
define_corners tt ss
foreach corner {tt ss} {
    foreach family {AO INVBUF OA SEQ SIMPLE} {
        set files [glob $pdk/lib_unpacked/asap7sc7p5t_${family}_RVT_[string toupper $corner]_nldm_*.lib]
        if {[llength $files]!=1} {error "library ambiguity"}
        read_liberty -corner $corner [lindex $files 0]
    }
}
read_db /work/post_cts.odb
source $pdk/setRC.tcl
read_sdc /work/post_cts.sdc
set block [ord::get_db_block]
if {[$block getName] ne $top} {error "wrong top"}
set area [$block getDieArea]
set side [expr {double([$area dx])/[$block getDbUnitsPerMicron]}]
set_dont_use {*x1p*_ASAP7* *xp*_ASAP7* SDF* ICG*}
set_routing_layers -signal M2-M7 -clock M4-M7
set_global_routing_layer_adjustment M2-M7 0.25
set_propagated_clock [all_clocks]
estimate_parasitics -placement
report_worst_slack -max -digits 4
report_worst_slack -min -digits 4
report_tns -digits 4
puts "MXM_CONTROL_FROM_CTS"
check_placement
global_route -guide_file $work/route.guide -congestion_iterations 15 -allow_congestion -verbose
estimate_parasitics -global_routing
TCL
sed -n '/^puts "=== OR_METRICS_BEGIN /,$p' mxm.tcl >>control.tcl
grep -Fxq 'puts "MXM_VIEWS_DONE"' control.tcl
sha256sum mxm.v mxm.tcl post_cts.{odb,sdc} control.tcl "$F/run_native_mxm_control.sh" >sources.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=13g --memory-swap=13g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$ASAP7_PDK:/asap7:ro" \
    -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /work/control.tcl' >openroad.log 2>&1
sha256sum --quiet -c sources.sha256
grep -Fx MXM_VIEWS_DONE openroad.log
grep 'slack (' openroad.log
if grep -Eq 'GRT-0026|Missing route to pin|^\[ERROR' openroad.log;then exit 1;fi
