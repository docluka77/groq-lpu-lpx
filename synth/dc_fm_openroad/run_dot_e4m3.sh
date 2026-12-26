#!/usr/bin/env bash
# Fresh independent two-edge mode-5 regression. Preserve failing traces, too.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh E4M3 scale test output}")
mkdir "$out"
mkdir "$out/tmp"
export TMPDIR="$out/tmp" TEMP="$out/tmp" TMP="$out/tmp"
cd "$REPO"
rtl=rtl/groq_mxfp8_nvfp4_dot_engine.sv
tb=uvm_tb/vcs/dot_e4m3
flow=synth/dc_fm_openroad
{ date -u; hostname; git rev-parse HEAD; echo "CPUs $OR_CPUS PID $$"; command -v vcs; } >"$out/host.log"
sha256sum "$rtl" "$tb/tb.sv" "$tb/check.py" "$flow/run_dot_e4m3.sh" "$flow/flow_env.sh" >"$out/source.sha256"
cp "$rtl" "$out/dut.sv"
cp "$tb/tb.sv" "$tb/check.py" "$out/"
cd "$out"
sha256sum dut.sv tb.sv check.py >inputs.sha256
taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps dut.sv tb.sv \
  -top tb_dot_e4m3 -o simv >build.log 2>&1
taskset -c "$OR_CPUS" ./simv >run.log 2>&1
! grep -Eq '^(Fatal:|Error-|Error:|Assertion .*failed)' run.log || exit 1
test "$(grep -cx 'DOT_E4M3_CAPTURE 262144' run.log)" = 1
rc=0
taskset -c "$OR_CPUS" python3 -B check.py ports.tsv >report.json || rc=$?
sha256sum --quiet -c inputs.sha256
sha256sum ports.tsv report.json run.log build.log >outputs.sha256
cd "$REPO"
sha256sum --quiet -c "$out/source.sha256"
if ((rc)); then head -n 14 "$out/report.json"; exit "$rc"; fi
echo 'DOT_E4M3_PASS vectors=262144 scale_pairs=65536 streams=4'
