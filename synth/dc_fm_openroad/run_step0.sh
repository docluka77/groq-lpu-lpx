#!/usr/bin/env bash
# Run from a configured Linux shell. Leave simulator builds outside the checkout.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:-$GROQ_RUNS/step0-$(date +%Y%m%d-%H%M%S)}")
mkdir -p "$(dirname "$out")"
mkdir "$out"
cd "$REPO"
export STORIES_MODEL=${STORIES_MODEL:-$GROQ_RUNS/models/stories260k}
export PYTHONDONTWRITEBYTECODE=1 OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
export LC_ALL=C PYTHONUTF8=1
echo "Step 0 logs in $out"
{
  hostname
  git rev-parse HEAD
  git status --short
  verilator --version
  python3 --version
  echo "CPU affinity $OR_CPUS, one VCS job"
} | tee "$out/environment.log"
for file in stories260K.bin tok512.model; do
  test -r "$STORIES_MODEL/$file" || { echo "Missing $STORIES_MODEL/$file" >&2; exit 1; }
done
sha256sum "$STORIES_MODEL"/{stories260K.bin,tok512.model} > "$out/assets.sha256"
mapfile -t rtl < <(grep -E '^(rtl|sram_ip)/.*\.sv$' uvm_tb/vcs/chip_commercial/sources.f)
for cdc in 0 1; do
  taskset -c "$OR_CPUS" verilator --lint-only -Wall -Irtl -Isram_ip \
    "-GP_ENABLE_AXIS_CDC=1'b$cdc" --top-module groq_lpu_chip_top "${rtl[@]}" \
    > "$out/lint$cdc.log" 2>&1
  echo "Lint CDC=$cdc PASS"
done
taskset -c "$OR_CPUS" python3 uvm_tb/vcs/run.py --out "$out/vcs" --jobs 1 chip_commercial | tee "$out/vcs.log"
for seed in {9501..9507}; do
  grep -qx "chip_commercial chip_commercial_test $seed PASS" "$out/vcs.log"
done
grep -Fx 'DOT_APB_PASS modes=8 cycles=64 valid=32 bubbles=32 cfg_writes=8 sweep_reads=24 csr_holds=8 soft_reset=1 hard_reset=1' \
  "$out/vcs/chip_commercial/07_chip_commercial_test_9507/sim.log"
grep -Fx 'DOT_APB_SCALE_PASS mode=5 subnormal=3 min_normal=1 zero=1 csr_reads=5' \
  "$out/vcs/chip_commercial/07_chip_commercial_test_9507/sim.log"
taskset -c "$OR_CPUS" python3 sw/groq_server.py --self-test --tokenizer "$STORIES_MODEL/tok512.model" \
  --out "$out/server.json" > "$out/server.log" 2>&1
grep -q '"self_test": "PASS"' "$out/server.json"
echo "Step 0 PASS"
