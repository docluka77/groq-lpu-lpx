#!/usr/bin/env bash
# Direct or compositional DOT comparison. Both leave the mode unrestricted.
set -euo pipefail
if (( $# < 1 || $# > 2 )) || { (( $# == 2 )) && [[ $2 != --sum-cut ]]; }; then
  echo "usage: $0 FRESH_OUTPUT_DIRECTORY [--sum-cut]" >&2
  exit 2
fi
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow=$REPO/synth/dc_fm_openroad
out=$(realpath -m "$1")
base=a5fd3c1d23679b5728b1e99b92f8a27234837577
gold=a5b16679f75cb836fa6fa4a593533fa899a23257d51fc1b285c8e62f33b9de56
rtl=rtl/groq_mxfp8_nvfp4_dot_engine.sv
kind=direct
expected=281
if (( $# == 2 )); then kind=sum_cut; expected=345; fi
mkdir "$out"
cd "$out"
mkdir -p ref/rtl impl/rtl scratch
export TMPDIR=$out/scratch TMP=$out/scratch TEMP=$out/scratch
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
export FM_SCRIPT=$flow/fm_dot_rtl.tcl

# Read the exact reference object, then snapshot the possibly uncommitted implementation.
git -C "$REPO" show "$base:$rtl" >"ref/$rtl"
printf '%s  %s\n' "$gold" "ref/$rtl" | sha256sum --quiet -c -
sha256sum "$REPO/$rtl" "$flow"/{run_dot_rtl_lec.sh,fm_dot_rtl.tcl,fm_local.sh,flow_env.sh,dot_sum_cut.py} "$REPO/formal/dot_loop_step.sv" >source.sha256
cp "$REPO/$rtl" "impl/$rtl"
cmp "$REPO/$rtl" "impl/$rtl"
export DOT_LEC_KIND=$kind
if [[ "$kind" == sum_cut ]]; then
  python3 -B "$flow/dot_sum_cut.py" "$out"
  cat >loop.ys <<YS
read_slang --single-unit -DSYNTHESIS --top dot_loop_step dot_step_ref.sv dot_step_impl.sv $REPO/formal/dot_loop_step.sv
prep -top dot_loop_step -flatten
memory_map
opt -full
check -assert
sat -verify -prove bad 0
YS
  sha256sum *.sv loop.ys >steps.sha256
  taskset -c "$OR_CPUS" yosys -m slang -s loop.ys >loop.log 2>&1
  grep -F 'SAT proof finished - no model found: SUCCESS' loop.log
  sha256sum --quiet -c steps.sha256
fi
sha256sum "ref/$rtl" "impl/$rtl" source.sha256 >inputs.sha256
{
  hostname
  date -u
  ps -p $$ -o pid,pgid,lstart
  echo "Reference $base CPUs $OR_CPUS P_LANES=16 mode_i=unrestricted proof=$kind"
  git -C "$REPO" rev-parse HEAD
  command -v fm_shell
  cat inputs.sha256
  if cmp -s "ref/$rtl" "impl/$rtl"; then
    echo "IDENTICAL_RTL=1 (self-comparison only)"
  else
    echo "IDENTICAL_RTL=0"
  fi
} | tee host.log

check_inputs() {
  sha256sum --quiet -c inputs.sha256
  sha256sum --quiet -c source.sha256
  if [[ "$kind" == sum_cut ]]; then
    sha256sum --quiet -c steps.sha256
    cmp "$REPO/$rtl" impl.original.sv
    printf '%s  ref.original.sv\n' "$gold" | sha256sum --quiet -c -
  else
    cmp "$REPO/$rtl" "impl/$rtl"
  fi
}
check_inputs
source "$flow/fm_local.sh"
check_inputs
if grep -E '^[[:space:]]*Error:|^Verification (FAILED|INCONCLUSIVE|NOT RUN)' fm.log; then
  exit 1
fi
grep -Fx "DOT_${kind}_VERIFY_SUCCEEDED" fm.log
grep '^Verification SUCCEEDED' fm.log
grep '^No unmatched points' unmatched.rpt
grep -F '0(0) Unmatched reference(implementation) compare points' fm.log
# 281 PI bits plus 64 free arithmetic bits in the compositional run. Compare all 59 stage-one and 105 stage-two register bits
# and all 105 output bits. Reject both missing and unexpected compare points.
awk -v expected="$expected" '
  /^[[:space:]]*[0-9]+ Matched primary inputs, black-box outputs/ {
    print; pi++; if ($1 != expected) bad=1
  }
  /^[[:space:]]*[0-9]+ Passing compare points/ {
    print; passing++; if ($1 != 269) bad=1
  }
  END { if (!pi || !passing || bad) exit 1 }
' fm.log
test -s matched.rpt
test -s passing.rpt
sha256sum host.log inputs.sha256 fm.log matched.rpt unmatched.rpt passing.rpt failing.rpt >reports.sha256
if [[ "$kind" == sum_cut ]]; then
  sha256sum loop.log steps.sha256 >>reports.sha256
  echo "DOT_SUM_CONSUMER_PASS loop=1 points=269 inputs=345 requires=prove_dot_stage.sh"
else
  echo DOT_RTL_LEC_PASS
fi
