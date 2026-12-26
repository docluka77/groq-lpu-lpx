#!/usr/bin/env bash
# Replay the archived 4 x 16 tree trace on the RTL and reject malformed inputs.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../../.." && pwd)
vec=$(realpath -e "${1:?path to spec_05b_7b_vcs_vec.txt}")
meta=$(realpath -e "${2:?path to spec_05b_7b_meta.json}")
out=$(realpath -m "${3:?fresh output directory}")
: "${OR_CPUS:?choose one available CPU}"
[[ $OR_CPUS =~ ^[0-9]+$ ]]
mkdir "$out"
cd "$out"
mkdir tmp
export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp" MAKEFLAGS=-j1 OMP_NUM_THREADS=1
{
  hostname
  date -u
  git -C "$repo" rev-parse HEAD
  echo "PID $$ CPU $OR_CPUS"
} >host.log
sha256sum "$vec" "$meta" "$here"/{run_replay.sh,check_replay.py,tb.sv,top.txt,sources.f} \
  "$repo/rtl/groq_spec_decode_tree_sampler.sv" >inputs.sha256
taskset -c "$OR_CPUS" python3 -B "$here/check_replay.py" "$vec" "$meta" | tee preflight.log
sources=()
while IFS= read -r line || [[ -n $line ]]; do
  case "$line" in
    +incdir+*) sources+=("+incdir+$repo/${line#+incdir+}") ;;
    *.sv) sources+=("$repo/$line") ;;
    *) echo "Unexpected source entry $line" >&2; exit 1 ;;
  esac
done <"$here/sources.f"
taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps -ntb_opts uvm-1.2 \
  -top "$(cat "$here/top.txt")" "${sources[@]}" -o "$out/simv" >compile.log 2>&1

run_case() {
  local name=$1 src=$2 tag=$3 rc=0
  mkdir "$name"
  (
    cd "$name"
    timeout 90s taskset -c "$OR_CPUS" "$out/simv" +UVM_TESTNAME=spec_05b_7b_test \
      +ntb_random_seed=9955 +UVM_VERBOSITY=UVM_LOW +EXPECTED_STEPS=64 \
      "+VEC_FILE=$src" "+OUT_FILE=$out/$name/rtl.txt" >sim.log 2>&1 || rc=$?
    grep -Eq '^UVM_ERROR[[:space:]]*:[[:space:]]*0[[:space:]]*$' sim.log
    if [[ $tag == NEW_UVM_PASS ]]; then
      test "$rc" = 0
      grep -Eq '^UVM_FATAL[[:space:]]*:[[:space:]]*0[[:space:]]*$' sim.log
      grep -E '^UVM_INFO .*\[NEW_UVM_PASS\] .*steps=64 ' sim.log
      if grep -Ei '^(Error-|Fatal-|Assertion .*failed)' sim.log; then exit 1; fi
    else
      [[ $rc == 0 || $rc == 1 ]]
      grep -Eq '^UVM_FATAL[[:space:]]*:[[:space:]]*1[[:space:]]*$' sim.log
      grep -F "[$tag]" sim.log | grep '^UVM_FATAL '
      if grep -F '[NEW_UVM_PASS]' sim.log; then exit 1; fi
    fi
  )
}
run_case observed "$vec" NEW_UVM_PASS
taskset -c "$OR_CPUS" python3 -B "$here/check_replay.py" "$vec" "$meta" observed/rtl.txt | tee results.log
: >empty.txt
head -n 63 "$vec" >short.txt
{ cat "$vec"; head -n 1 "$vec"; } >extra.txt
sed '1s/^T/B/' "$vec" >kind.txt
sed '1s/^T ./T x/' "$vec" >unknown.txt
for case_id in empty short extra;do run_case "$case_id" "$out/$case_id.txt" SPEC_COUNT;done
for case_id in kind unknown;do run_case "$case_id" "$out/$case_id.txt" SPEC_VECTOR;done
sha256sum --quiet -c inputs.sha256
sha256sum observed/rtl.txt >outputs.sha256
echo 'SPEC_CAPTURE_GUARDS_PASS malformed_cases=5'
