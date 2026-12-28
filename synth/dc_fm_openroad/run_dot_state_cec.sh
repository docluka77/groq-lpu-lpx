#!/usr/bin/env bash
# Independent two-state next-state CEC of the 16-lane DOT and ASAP7 netlist.
# The matched report gives a candidate correspondence only. No FM verdict
# is inferred from it. The proof checks every bit of this relation.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow=$REPO/synth/dc_fm_openroad
top=groq_mxfp8_nvfp4_dot_engine
probe=$(realpath -e "${1:?DOT map probe}")
fm=$(realpath -e "${2:?Formality run with merged duplicate registers}")
out=$(realpath -m "${3:?new output directory}")
rtl=$REPO/rtl/$top.sv
lib=$ASAP7_PDK/lib_unpacked/asap7_rvt_tt_comb.lib
[[ $lib != *[[:space:]]* ]]
export OR_CPUS=${OR_CPUS%%[,-]*}
[[ $OR_CPUS =~ ^[0-9]+$ ]]
taskset -pc "$OR_CPUS" $$ >/dev/null
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
check_inputs() {
    (cd "$probe" && sha256sum --quiet -c inputs.sha256 mapped.sha256 reports.sha256)
    (cd "$fm" && sha256sum --quiet -c inputs.sha256)
    cmp "$rtl" "$probe/dot.sv"
    cmp "$rtl" "$fm/dut.sv"
    cmp "$probe/mapped.v" "$fm/mapped.v"
    grep -Fxq "read_slang --single-unit --keep-hierarchy -DSYNTHESIS --top $top -G P_LANES=16 dot.sv" "$probe/map.ys"
    grep -Fxq "abc -liberty $lib -D 1200" "$probe/map.ys"
}
check_inputs
mkdir "$out"
cd "$out"
mkdir scratch
export TMPDIR="$out/scratch" TEMP="$out/scratch" TMP="$out/scratch"
{ date -u; hostname; taskset -pc $$; git -C "$REPO" rev-parse HEAD; yosys -V; yosys-abc -c version; } >host.log
sha256sum "$rtl" "$lib" "$probe"/{map.ys,mapped.v} "$fm/reports/matched.rpt" \
    "$flow"/{run_dot_state_cec.sh,dot_state_cec.py,dot_state_aig.py} >inputs.sha256
cp "$rtl" dot.sv
cp "$probe/mapped.v" mapped.v
cat >read.ys <<YS
read_slang --single-unit --keep-hierarchy -DSYNTHESIS --top $top -G P_LANES=16 dot.sv
proc
opt_clean
write_json ref.json
design -reset
read_verilog mapped.v
write_json gate.json
YS
yosys -m slang -s read.ys >read.log 2>&1
python3 -B "$flow/dot_state_cec.py" "$fm/reports/matched.rpt" | tee relation.log
for side in ref gate;do
 cat > "$side.ys" <<YS
read_json ${side}_step.json
YS
 if [[ $side == ref ]];then
  echo "synth -top $top -noabc" >>"$side.ys"
 else
  echo "read_liberty -ignore_miss_func $ASAP7_PDK/lib_unpacked/asap7_rvt_tt_comb.lib" >>"$side.ys"
  echo "hierarchy -check -top $top" >>"$side.ys"
 fi
 cat >> "$side.ys" <<YS
flatten
opt_clean -purge
opt
techmap
opt_clean -purge
aigmap
opt_clean -purge
check -assert
stat
write_aiger -symbols $side.aig
YS
 yosys -m slang -s "$side.ys" >"$side.log" 2>&1
 head -1 "$side.aig"
done
python3 -B "$flow/dot_state_aig.py" | tee symbols.log
timeout -k 10s 60s yosys-abc -c 'cec -T 20 gate.aig mutant.aig' >negative.log 2>&1
grep -F 'Networks are NOT EQUIVALENT' negative.log
grep -F 'Output successor[19]:' negative.log
for group in rest tree; do
    timeout -k 30s 1800s yosys-abc -c "cec -T 750 -v ref_$group.aig gate_$group.aig" >"$group.log" 2>&1
    grep -E '^Networks are equivalent\.' "$group.log"
done
check_inputs
cmp dot.sv "$rtl"
cmp mapped.v "$probe/mapped.v"
sha256sum --quiet -c inputs.sha256
sha256sum inputs.sha256 *.ys *.log *.aig *.json >products.sha256
echo "DOT_ASAP7_CEC_PASS related_states=161 redundant_sign=3 next=164 outputs=105"
