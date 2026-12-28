#!/usr/bin/env bash
# See docs/DOT_GATE.md. Require a fresh run_dot_map_probe.sh product from this RTL.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
if (( $# != 3 )); then echo "usage: $0 vcs|fm PROBE_DIR NEW_OUTPUT_DIR" >&2; exit 2; fi
mode=$1
probe=$(realpath -e "$2")
out=$(realpath -m "$3")
flow=$REPO/synth/dc_fm_openroad
rtl=$REPO/rtl/groq_mxfp8_nvfp4_dot_engine.sv
tb=$REPO/uvm_tb/vcs/dot_e4m3
top=groq_mxfp8_nvfp4_dot_engine
cells=$(realpath -e "$ASAP7_PDK/verilog/stdcell")/asap7sc7p5t
comb=("${cells}"_{AO,INVBUF,OA,SIMPLE}_RVT_TT_201020.v)
case $mode in
  vcs) seq=${cells}_SEQ_RVT_TT_220101.v ;;
  fm) seq=$flow/asap7_seq_true.v ;;
  *) echo 'select vcs or fm' >&2; exit 2 ;;
esac
export OR_CPUS=${OR_CPUS%%[,-]*}
[[ $OR_CPUS =~ ^[0-9]+$ ]]
taskset -pc "$OR_CPUS" $$ >/dev/null
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
check_map() (
  cd "$probe"
  sha256sum --quiet -c inputs.sha256 mapped.sha256 reports.sha256
  cmp "$rtl" dot.sv
  grep -Fqx "write_verilog -noattr mapped.v" map.ys
  grep -Fqx "read_slang --single-unit --keep-hierarchy -DSYNTHESIS --top $top -G P_LANES=16 dot.sv" map.ys
)
check_map
mkdir "$out"
cd "$out"
mkdir scratch
export TMPDIR="$out/scratch" TEMP="$out/scratch" TMP="$out/scratch"
{ date -u; hostname; git -C "$REPO" rev-parse HEAD; taskset -pc $$; ps -p $$ -o pid,pgid,lstart; echo "$mode $probe $out"; } >host.log
sha256sum "$rtl" "$probe"/{mapped.v,map.ys,inputs.sha256,mapped.sha256,reports.sha256} \
  "${comb[@]}" "$seq" "$flow"/{flow_env.sh,run_dot_gate.sh,fm_local.sh,fm_equiv.tcl} \
  "$tb"/{tb.sv,tb_mapped.sv,check.py} >source.sha256
cp "$probe/mapped.v" mapped.v
cp "$rtl" dut.sv
sha256sum mapped.v dut.sv >inputs.sha256
check_run() {
  sha256sum --quiet -c source.sha256 inputs.sha256
  cmp mapped.v "$probe/mapped.v"
  cmp dut.sv "$rtl"
  check_map
}
check_run
if [[ $mode == fm ]]; then
  export FM_TOP=$top FM_OUT="$out/reports" FM_RTL_FILES=dut.sv
  export FM_GATE_NETLIST="$out/mapped.v" FM_PARAMS=P_LANES=16
  export FM_LIB_MODE=asap7_v FM_SVF="" FM_HIER_LEAF="" FM_MERGE_DUP_REGS=${GROQ_DOT_MERGE_DUP_REGS:-0}
  [[ $FM_MERGE_DUP_REGS =~ ^[01]$ ]]
  export FM_ASAP7_STD_V="${comb[*]} $seq" FM_SCRIPT="$flow/fm_equiv.tcl"
  source "$flow/fm_local.sh"
  check_run
  grep -Fx "FM_EQUIV_PASS top=$top mode=asap7_v" fm.log
  grep '^Verification SUCCEEDED' fm.log
  ! grep -Eq '^[[:space:]]*Error:|^Verification (FAILED|INCONCLUSIVE|NOT RUN)' fm.log || exit 1
  grep '^No unmatched points' reports/unmatched.rpt
  grep -F '0(0) Unmatched reference(implementation) compare points' fm.log
  sha256sum host.log source.sha256 inputs.sha256 fm.log reports/*.rpt >reports.sha256
  echo DOT_GATE_FM_PASS
  exit
fi
# Only rename the single module declaration. The gate port list has no parameters.
test "$(grep -c '^module ' mapped.v)" = 1
test "$(grep -c "^module $top(" mapped.v)" = 1
sed "s/^module $top(/module dot_asap7_mapped(/" mapped.v >gate.v
sed "s/^module dot_asap7_mapped(/module $top(/" gate.v | cmp - mapped.v
test "$(grep -Fc "$top #(.P_LANES(16)) dut (.*);" "$tb/tb.sv")" = 1
sed "s/$top #(.P_LANES(16)) dut/dot_asap7_mapped dut/" "$tb/tb.sv" >sweep.sv
grep -Fq 'dot_asap7_mapped dut (.*);' sweep.sv
cp "$tb/tb_mapped.sv" .
sha256sum gate.v sweep.sv tb_mapped.sv >>inputs.sha256
for testname in mapped e4m3; do
  if [[ $testname == mapped ]]; then sources=(dut.sv tb_mapped.sv); else sources=(sweep.sv); fi
  vcs -full64 -sverilog -timescale=1ns/1ps -Mdir="csrc_$testname" \
    "${comb[@]}" "$seq" gate.v "${sources[@]}" -top "tb_dot_$testname" \
    -o "simv_$testname" >"build_$testname.log" 2>&1
  "./simv_$testname" >"run_$testname.log" 2>&1
  ! grep -Ei '^(Fatal:|Error-|Error:|Assertion .*failed)|timing violation' "run_$testname.log" || exit 1
  if [[ $testname == mapped ]]; then
    grep -E '^DOT_GATE_COMPARE samples=8192 .* modes=ff resets=17$' run_mapped.log
    # Some VCS builds exit 0 after $fatal. Require the precise failed bit and cycle.
    rc=0
    ./simv_mapped +BREAK_ACCUM >run_negative.log 2>&1 || rc=$?
    (( rc == 0 || rc == 1 ))
    test "$(grep -c '^Fatal:' run_negative.log)" = 1
    grep -E '^Fatal: .*tb_dot_mapped.compare_outputs:' run_negative.log
    grep -Fx 'GATE_MISMATCH sample=3 gold=100001200000024004590000000 gate=100001200000024014590000000' run_negative.log
    ! grep -q DOT_GATE_COMPARE run_negative.log || exit 1
  else
    grep -Fx 'DOT_E4M3_CAPTURE 262144' run_e4m3.log
  fi
done
python3 -B "$tb/check.py" ports.tsv >report.json
check_run
sha256sum host.log source.sha256 inputs.sha256 run_*.log build_*.log ports.tsv report.json >reports.sha256
echo DOT_GATE_VCS_PASS
