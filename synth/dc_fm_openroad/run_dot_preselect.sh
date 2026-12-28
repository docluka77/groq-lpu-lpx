#!/usr/bin/env bash
# Two real DOT engines, with matched external inputs and a frozen RTL reference.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh DOT simulation directory}")
base=a01898d408b7faa6fc0200f74cee675d8fc3b2da
rtl=rtl/groq_mxfp8_nvfp4_dot_engine.sv
tb=uvm_tb/vcs/dot_preselect/tb.sv
flow=synth/dc_fm_openroad
mkdir "$out"
mkdir "$out/tmp"
export TMPDIR="$out/tmp" TEMP="$out/tmp" TMP="$out/tmp"
cd "$REPO"
{
  date -u
  hostname
  echo "Reference $base CPUs $OR_CPUS PID $$"
  git rev-parse HEAD
  command -v vcs
} >"$out/host.log"
sha256sum "$rtl" "$tb" "$flow/run_dot_preselect.sh" "$flow/flow_env.sh" >"$out/source.sha256"
git show "$base:$rtl" >"$out/original.sv"
cp "$rtl" "$out/candidate.sv"
cp "$tb" "$out/tb.sv"
cd "$out"
echo "4d5d6e52da8e8654d2c21d087268a963cfe906a709ed4466699452850464dcee  original.sv" | sha256sum -c -
echo "f6d7d60250bbafff857f87a31f54f2239d0edc10bba08d2e04e7667524fbd4bd  candidate.sv" | sha256sum -c -
if cmp -s original.sv candidate.sv; then
  echo "No DOT RTL change. Apply dot_preselect_trial.patch in a separate worktree to reproduce the trial." >&2
  exit 2
fi
sed -e 's/GROQ_MXFP8_NVFP4_DOT_ENGINE_SV/GROQ_MXFP8_NVFP4_DOT_ENGINE_REF_SV/g' \
    -e 's/\bgroq_mxfp8_nvfp4_dot_engine\b/groq_mxfp8_nvfp4_dot_engine_ref/g' original.sv >reference.sv
grep -q '^module groq_mxfp8_nvfp4_dot_engine_ref #' reference.sv
grep -q '^module groq_mxfp8_nvfp4_dot_engine #' candidate.sv
sha256sum original.sv reference.sv candidate.sv tb.sv >inputs.sha256
taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps \
  reference.sv candidate.sv tb.sv -top tb_dot_preselect -o simv >build.log 2>&1
taskset -c "$OR_CPUS" ./simv >run.log 2>&1
if grep -Eq '^(Fatal:|Error-|Error:|Assertion .*failed)' run.log; then exit 1; fi
test "$(grep -c '^DOT_PRESELECT_PASS ' run.log)" = 1
sha256sum --quiet -c inputs.sha256
cd "$REPO"
cmp "$rtl" "$out/candidate.sv"
cmp "$tb" "$out/tb.sv"
sha256sum --quiet -c "$out/source.sha256"
grep '^DOT_PRESELECT_PASS ' "$out/run.log"
