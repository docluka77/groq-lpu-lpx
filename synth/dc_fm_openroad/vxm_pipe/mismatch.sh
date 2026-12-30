#!/usr/bin/env bash
set -euo pipefail
base=$(realpath "$1")
pipe=$(realpath "$2")
out=$(realpath -m "$3")
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TMP="$PWD" TEMP="$PWD" OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
sha256sum "$base"/{linear.hex,simv} "$pipe"/{linear.hex,simv} >inputs.sha256
mismatch() {
    local dut=$1 dir=$2 name=$3 rc=0
    mkdir "$name"
    (cd "$name"; timeout 180 "$dut/simv" +UVM_TESTNAME=linear_test +ntb_random_seed=9700 +UVM_VERBOSITY=UVM_LOW "+DIR=$dir") >"$name/sim.log" 2>&1 || rc=$?
    test "$rc" -le 1
    test "$(grep -c '^UVM_FATAL .*\[TRANSPORT\]' "$name/sim.log")" = 1
    grep -Eq '^UVM_FATAL +: +1$' "$name/sim.log"
    grep -Eq '^UVM_ERROR +: +0$' "$name/sim.log"
    if grep -Eq 'NEW_UVM_PASS|^Error-|^Fatal-' "$name/sim.log";then exit 1;fi
    echo "TRANSPORT_REJECTED $name"
}
mismatch "$pipe" "$base" old_image
mismatch "$base" "$pipe" new_image
sha256sum --quiet -c inputs.sha256
