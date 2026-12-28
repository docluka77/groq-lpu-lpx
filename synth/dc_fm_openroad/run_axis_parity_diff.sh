#!/usr/bin/env bash
# Replay against the last pre-change AXI ingress bridge. Use a fresh run directory.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
base=f10263641ebb4067f1e1c047e28b581fcf218233
rtl=rtl/groq_axis_dma_bridge.sv
tb=formal/axis_parity_diff.sv
flow=synth/dc_fm_openroad
deps=(rtl/groq_rst_sync.sv rtl/groq_async_fifo_cdc.sv)
out=$(realpath -m "${1:?fresh AXI parity simulation directory}")
mkdir "$out"
mkdir "$out/tmp"
export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp"
cd "$out"
# Preserve partial logs, input snapshots and the failing step on errors.
stage=inputs
finish() {
  local rc=$?
  trap - EXIT
  cd "$out"
  shopt -s nullglob
  printf 'stage=%s exit=%s\n' "$stage" "$rc" >status.txt
  sha256sum ./*.log ./*.sha256 status.txt >receipt.sha256
  if ((rc)); then echo "AXIS_PARITY_DIFF_FAIL $stage $out" >&2; fi
  exit "$rc"
}
trap finish EXIT
{
  date -u
  hostname
  echo "Reference $base CPUs $OR_CPUS PID $$"
  git -C "$REPO" rev-parse HEAD
  command -v vcs
} >host.log
(
  cd "$REPO"
  sha256sum "$rtl" "$tb" "${deps[@]}" "$flow/run_axis_parity_diff.sh" "$flow/flow_env.sh"
) >source.sha256
git -C "$REPO" show "$base:$rtl" >original.sv
echo 'ad8847b97ad5ab6699cc46ed9be837cb60491a914ea0d90383653182ae1dcc83  original.sv' | sha256sum --quiet -c -
cp "$REPO/$rtl" candidate.sv
cp "$REPO/$tb" tb.sv
for dep in "${deps[@]}"; do cp "$REPO/$dep" .; done
if cmp -s original.sv candidate.sv; then
  echo 'No bridge change to validate.' >&2
  exit 2
fi
sed -e 's/GROQ_AXIS_DMA_BRIDGE_SV/GROQ_AXIS_DMA_BRIDGE_REF_SV/g' \
    -e 's/\bgroq_axis_dma_bridge\b/groq_axis_dma_bridge_ref/g' original.sv >reference.sv
grep -q '^module groq_axis_dma_bridge_ref #' reference.sv
grep -q '^module groq_axis_dma_bridge #' candidate.sv
sha256sum original.sv reference.sv candidate.sv groq_rst_sync.sv groq_async_fifo_cdc.sv tb.sv >inputs.sha256
stage=build
build=(taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps
       groq_rst_sync.sv groq_async_fifo_cdc.sv reference.sv candidate.sv tb.sv
       -top tb_axis_parity_diff -o simv)
run=(taskset -c "$OR_CPUS" ./simv)
printf '%q ' "${build[@]}" >>host.log
printf '\n' >>host.log
printf '%q ' "${run[@]}" >>host.log
printf '\n' >>host.log
"${build[@]}" >build.log 2>&1
stage=simulation
"${run[@]}" >run.log 2>&1
stage=checks
if grep -Eq '^(Fatal:|Error-|Error:|Assertion .*failed)' run.log; then exit 1; fi
test "$(grep -c '^AXIS_PARITY_CASE_PASS ' run.log)" = 2
for mode in 0 1; do
  test "$(grep -c "^AXIS_PARITY_CASE_PASS async=$mode .* faults=$mode$" run.log)" = 1
done
test "$(grep -cx 'AXIS_PARITY_FAULT_PASS bit=37 syndrome=0010 accepted=1' run.log)" = 1
test "$(grep -cx 'AXIS_PARITY_DIFF_PASS configs=2' run.log)" = 1
sha256sum --quiet -c inputs.sha256
(cd "$REPO" && sha256sum --quiet -c "$out/source.sha256")
cmp "$REPO/$rtl" candidate.sv
cmp "$REPO/$tb" tb.sv
for dep in "${deps[@]}"; do cmp "$REPO/$dep" "${dep##*/}"; done
stage=complete
grep '^AXIS_PARITY_.*PASS' run.log
