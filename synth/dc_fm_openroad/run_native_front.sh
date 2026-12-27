#!/usr/bin/env bash
# Frontend and structural checks. Run DC mapping and Formality separately.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
review=0
if [[ ${1:-} == --verify ]]; then review=1; shift; fi
d=$(realpath -m "${1:?pass a fresh output directory}")
cd "$REPO"
verify_results() {
    test -s "$d/rtl.sha256"
    grep '^NATIVE_FRONTEND_OK' "$d/analyze.log"
    if grep '^Error:' "$d/analyze.log"; then exit 1; fi
    test "$(grep -c 'Compiling source file' "$d/analyze.log")" -ge "$(grep -cE '^[a-z].*\.sv$' uvm_tb/vcs/native_layer/dut.f)"
    grep -q 'Verilator: Built from' "$d/lint.log"
    if grep -E '^%(Warning|Error)' "$d/lint.log"; then exit 1; fi
    test -s "$d/native.il"
    local modules
    modules=$(LC_ALL=C grep -c '^module ' "$d/native.il")
    test "$modules" -gt 0
    test "$(grep -c '^Checking module ' "$d/native.log")" -eq "$modules"
    echo "Yosys checked $modules RTLIL modules"
    # slang writes diagnostics to stdout, outside Yosys's -L stream.
    grep -Fx 'Build succeeded: 0 errors, 0 warnings' "$d/console.log"
    grep '^End of script.' "$d/console.log"
    grep 'Found and reported 0 problems' "$d/native.log"
    if grep -E '^Warning:|^ERROR:' "$d/native.log" "$d/console.log"; then exit 1; fi
    sha256sum --quiet -c "$d/rtl.sha256"
    echo "Native frontend checks passed"
}
if ((review)); then verify_results; exit 0; fi
mkdir "$d"
export d REPO
taskset -pc "${OR_CPUS%%,*}" "$$"
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
date; hostname; ps -p $$ -o pid,pgid,lstart,comm
f=uvm_tb/vcs/native_layer/dut.f
mapfile -t rtl < <(grep -E '^[a-z].*\.sv$' "$f")
sha256sum "${rtl[@]}" rtl/groq_switch_elastic.sv rtl/groq_mxm_zero_select.sv rtl/groq_banked_sram.sv "$f" > "$d/rtl.sha256"
export DC_FULL_FILES="$(realpath "${rtl[@]}" | xargs)"
cat > "$d/analyze.tcl" <<'TCL'
set_host_options -max_cores 1
set target_library [list class.db]
set link_library [list * class.db gtech.db]
set search_path [concat [list . "$::env(REPO)/rtl" "$::env(REPO)/sram_ip"] $search_path]
define_design_lib WORK -path ./work
if { [analyze -format sverilog -define {SYNTHESIS} $::env(DC_FULL_FILES)] != 1 } {exit 1}
puts "NATIVE_FRONTEND_OK"
exit 0
TCL
(cd "$d"; timeout -k 10 180 dc_shell -no_gui -f analyze.tcl > analyze.log 2>&1)
grep '^NATIVE_FRONTEND_OK' "$d/analyze.log"
if grep '^Error:' "$d/analyze.log"; then exit 1; fi
test "$(grep -c 'Compiling source file' "$d/analyze.log")" -ge "${#rtl[@]}"
"${VERILATOR:-verilator}" --lint-only -Wall -j 1 --top-module groq_native_cluster \
  --Mdir "$d" -f "$f" > "$d/lint.log" 2>&1
if grep -E '^%(Warning|Error)' "$d/lint.log"; then exit 1; fi
cat > "$d/native.ys" <<YS
read_slang --single-unit --keep-hierarchy --unroll-limit=100000 -DSYNTHESIS -j 1 --top groq_native_cluster $(xargs < "$f")
hierarchy -check -top groq_native_cluster
# Remove dead frontend temporaries before checking live connections.
opt -fast -noff -keepdc
memory_collect
opt_clean
stat
write_rtlil "$d/native.il"
check -assert
YS
# The unrolled eight-LPU hierarchy is large. Leave a restart point.
(ulimit -v 12582912; timeout -k 15 5400 yosys -m slang -L "$d/native.log" -s "$d/native.ys" > "$d/console.log" 2>&1)
verify_results
