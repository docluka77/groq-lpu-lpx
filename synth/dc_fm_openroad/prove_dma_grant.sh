#!/usr/bin/env bash
# Same-state combinational equivalence, independent beat contract, concrete
# witnesses and one directed broadcast interlock mutation. Two-state only.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?pass a fresh DMA grant proof directory}")
mkdir "$out"
mkdir "$out/tmp"
export TMPDIR="$out/tmp" TEMP="$out/tmp" TMP="$out/tmp"
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
cd "$REPO"
base=a01898d408b7faa6fc0200f74cee675d8fc3b2da
rtl=rtl/groq_pcie_c2c_dma.sv
pkg=rtl/groq_pkg.sv
flow=synth/dc_fm_openroad
{
    date -u; hostname; echo "PID $$ CPUs $OR_CPUS base $base"
    git rev-parse HEAD
    taskset -c "$OR_CPUS" yosys -V
} >"$out/host.log"
sha256sum "$rtl" "$pkg" formal/dma_grant_miter.sv "$flow"/{flow_env.sh,prove_dma_grant.sh,extract_dma_grant.py} >"$out/source.sha256"
git show "$base:$rtl" >"$out/old.sv"
git show "$base:$pkg" >"$out/groq_pkg.sv"
cmp "$pkg" "$out/groq_pkg.sv"
cp "$rtl" "$out/new.sv"
cp formal/dma_grant_miter.sv "$flow/extract_dma_grant.py" "$out/"
cd "$out"
taskset -c "$OR_CPUS" python3 -B extract_dma_grant.py
cat >proof.ys <<'YS'
read_slang --single-unit -DSYNTHESIS --top dma_grant_miter groq_pkg.sv gold.sv dut.sv dma_grant_miter.sv
prep -top dma_grant_miter -flatten
memory_map
opt -full
check -assert
sat -verify -timeout 45 -prove bad_match 0 -show-inputs -show-outputs
sat -verify -timeout 45 -prove bad_contract 0 -show-inputs -show-outputs
# Broadcast delivered atomically (0x9b), then a parity fault with ready high (0xb0).
sat -timeout 45 -set target_i 3 -set dut_ctrl 155 -show-inputs -show-outputs
sat -timeout 45 -set target_i 3 -set dut_ctrl 176 -show-inputs -show-outputs
design -reset
read_slang --single-unit -DSYNTHESIS --top dma_grant_miter groq_pkg.sv gold.sv mutant.sv dma_grant_miter.sv
prep -top dma_grant_miter -flatten
memory_map
opt -full
check -assert
# East busy. The mutant leaks only a west write (0xc1 vs 0xc0).
sat -falsify -timeout 45 -prove bad_match 0 -set target_i 3 -set active_i 1 -set dma_payload_valid_i 1 -set dma_payload_data_i 0 -set dma_payload_parity_i 0 -set vliw_active_window_i 0 -set vliw_sram_busy_i 0 -set vliw_sram_w_busy_i 0 -set vliw_sram_e_busy_i 1 -set gold_ctrl 192 -set dut_ctrl 193 -show-inputs -show-outputs
YS
sha256sum old.sv new.sv groq_pkg.sv extract_dma_grant.py dma_grant_miter.sv gold.sv dut.sv mutant.sv proof.ys >inputs.sha256
taskset -c "$OR_CPUS" yosys -m slang -s proof.ys >proof.log 2>&1
test "$(grep -c '^SAT proof finished - no model found: SUCCESS!' proof.log)" = 2
test "$(grep -c '^SAT solving finished - model found:' proof.log)" = 2
test "$(grep -c '^SAT proof finished - model found: FAIL!' proof.log)" = 1
sha256sum --quiet -c inputs.sha256
sha256sum proof.log inputs.sha256 >outputs.sha256
cd "$REPO"
sha256sum --quiet -c "$out/source.sha256"
echo 'DMA_GRANT_PASS universal=2 witnesses=2 negative_controls=1'
