#!/usr/bin/env bash
# Two-state, edge-sampled RTL equivalence of the inferred SRAM. No macro
# bindings, reset timing, inter-edge glitches or X/Z semantics are modeled.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh SRAM write proof directory}")
base=426ed1bb8a3f0270b072d04e73239b7af6b1a842
rtl=sram_ip/groq_sram_macro_sp.sv
mkdir "$out"
cd "$out"
mkdir tmp
export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp"
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
git -C "$REPO" show "$base:$rtl" >baseline.sv
sed 's/^module groq_sram_macro_sp #(/module golden_sram_macro_sp #(/' baseline.sv >gold.sv
cp "$REPO/$rtl" candidate.sv
cp "$REPO/formal/sram_write_check.sv" .
{
    hostname
    date -u
    echo "Reference $base CPUs $OR_CPUS PID $$"
    taskset -c "$OR_CPUS" yosys -V
} >host.log

prepare_model() {
    cat <<YS
read_slang --single-unit --no-implicit-memories -DSYNTHESIS --top sram_write_check $1 candidate.sv sram_write_check.sv
prep -top sram_write_check -flatten
memory_map
async2sync
opt -full
techmap
opt -full
opt_clean
check -assert
YS
}

{
    prepare_model gold.sv
    cat <<'YS'
# The unreset array can hold any common image. The other state resets.
sat -seq 1 -verify -set rst_n 0 -set row_diff 0 -prove mismatch 0 -show-inputs -show-outputs
# Current outputs from any common state, with unrestricted inputs.
sat -seq 1 -verify -set state_diff 0 -prove output_diff 0 -show-inputs -show-outputs
# The sole induction hypothesis is equality of all 732 old state bits.
# Both samples have free inputs (including rst_n), with no initial values
# forced and no exclusions for invalid FSM codes, pending reads or sleep.
sat -seq 2 -verify -set-at 1 state_diff 0 -prove-skip 1 -prove mismatch 0 -show-inputs -show-outputs
YS
} >proof.ys

# Mutate a separate copy. Invert one ECC write bit. On a stalled read
# capture change (valid,bad) from (1,bad) to (bad,0), so exactly one saved
# bit flips depending on the verdict. Each witness must expose an isolated
# state mismatch even while every pin of the two SRAMs still agrees.
sed -e 's/eff_wdata = mbist_en ? bist_wdata_mux : wdata;/eff_wdata = mbist_en ? bist_wdata_mux : {~wdata[71], wdata[70:0]};/' \
    -e "s/saved_valid_q <= 1'b1;/saved_valid_q <= read_bad;/" \
    -e "s/saved_bad_q   <= read_bad;/saved_bad_q   <= 1'b0;/" gold.sv >mutant.sv
{
    prepare_model mutant.sv
    witness="sat -seq 2 -set rst_n 1 -set-at 1 state_diff 0 -set-at 2 state_diff 1 -set-at 2 mismatch 1 -set-at 2 output_diff 0 -set-at 2 march_diff 0 -show-inputs -show-outputs"
    write="$witness -set-at 1 slp_n 1 -set-at 1 ds_n 1 -set-at 1 sd_n 1 -set-at 1 mbist_en 0 -set-at 1 ce_n 0 -set-at 1 we_n 0 -set-at 1 addr 7 -set-at 1 bwe_n 255 -set-at 2 saved_diff 0"
    echo "$write -set-at 1 repair_en 0 -set-at 2 row_diff 128 -set-at 2 spare_diff 0"
    echo "$write -set-at 1 repair_en 1 -set-at 1 repair_addr 7 -set-at 2 row_diff 0 -set-at 2 spare_diff 1"
    sleep_capture="$witness -set-at 1 ds_n 1 -set-at 1 sd_n 1 -set-at 1 mbist_en 1 -set-at 1 slp_n 0 -set-at 2 row_diff 0 -set-at 2 spare_diff 0"
    echo "$sleep_capture -set-at 2 saved_diff 2"
    echo "$sleep_capture -set-at 2 saved_diff 1"
} >negative.ys

sha256sum baseline.sv gold.sv candidate.sv mutant.sv sram_write_check.sv proof.ys negative.ys \
    "$REPO/synth/dc_fm_openroad/prove_sram_write.sh" >inputs.sha256
for job in proof negative; do
    taskset -c "$OR_CPUS" yosys -m slang -s "$job.ys" >"$job.log" 2>&1
done
test "$(grep -c '^SAT proof finished - no model found: SUCCESS' proof.log)" = 3
test "$(grep -c '^SAT solving finished - model found:' negative.log)" = 4
cmp candidate.sv "$REPO/$rtl"
cmp sram_write_check.sv "$REPO/formal/sram_write_check.sv"
sha256sum --quiet -c inputs.sha256
echo "SRAM_WRITE_PASS base=$base rows=8 width=72 state_bits=732 output_bits=78 proofs=3 negative_witnesses=4" | tee result
