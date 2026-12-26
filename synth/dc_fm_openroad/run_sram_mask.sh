#!/usr/bin/env bash
# Validate functional binding and macro counts without invoking physical design.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh mask validation directory}")
host=${GROQ_MEM_HOST_WRITE_PORT-0}
if [[ ! $host =~ ^[01]$ ]]; then
    echo "GROQ_MEM_HOST_WRITE_PORT must be 0 or 1" >&2
    exit 2
fi
mkdir "$out"
printf '%s\n' "$host" >"$out/host_port"
rtl="$REPO/sram_ip/groq_sram_macro_sp.sv"
tb="$REPO/uvm_tb/vcs/sram_row_control/mask.sv"
macro="$ASAP7_PDK/verilog/fakeram7_2048x39.v"
slice="$REPO/sram_ip/groq_mem_slice.sv"
flow="$REPO/synth/dc_fm_openroad"
sha256sum "$rtl" "$tb" "$macro" "$slice" "$REPO"/sram_ip/{groq_mem_agu,groq_sram_ecc_secded}.sv \
    "$flow/run_asap7_7nm_signoff.sh" >"$out/inputs.sha256"
hostname
date -u
echo "PID $$ CPUs $OR_CPUS HOST_WRITE_PORT=$host"
for flavor in inferred masked compact compact_hw; do
    mkdir "$out/$flavor"
    cd "$out/$flavor"
    flags=()
    if [[ $flavor != inferred ]]; then flags=(+define+SYNTH_ASAP7_SRAM "$macro"); fi
    if [[ $flavor == compact* ]]; then flags+=(+define+TEST_COMPACT); fi
    if [[ $flavor == compact_hw ]]; then flags+=(+define+SYNTHESIS); fi
    taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps "${flags[@]}" \
        "$rtl" "$tb" -top tb_sram_mask -o simv >build.log 2>&1
    taskset -c "$OR_CPUS" ./simv >sim.log 2>&1
    echo "$flavor"
    grep -x 'MASK_PASS checked=1024' sim.log
    if [[ $flavor == compact ]]; then
        taskset -c "$OR_CPUS" ./simv +illegal >reject.log 2>&1 || true
        grep -F 'ASAP7_FULL_WORD_ONLY rejects a partial SRAM write' reject.log
        if grep -q '^MASK_PASS' reject.log; then exit 1; fi
    fi
done
cd "$out"
# Reuse the exact black-box interface from the mapping flow. An elaboration
# and synthesis cell count requires no SRAM Liberty timing model.
sed -n "/cat > .*fakeram7_bb.sv.*BBEOF/,/^BBEOF$/p" "$flow/run_asap7_7nm_signoff.sh" | sed '1d;$d' >bb.sv
grep -q 'module fakeram7_2048x39' bb.sv
for compact in 0 1; do
    expected=72
    if ((compact)); then expected=16; fi
    taskset -c "$OR_CPUS" yosys -m slang -q -l "slice$compact.log" -p "
      read_slang --single-unit --keep-hierarchy -DSYNTHESIS -DSYNTH_ASAP7_SRAM --top groq_mem_slice -G NUM_BANKS=4 -G BANK_ID_W=2 -G BANK_ADDR_W=11 -G BANK_DEPTH=2048 -G ASAP7_FULL_WORD_ONLY=$compact -G HOST_WRITE_PORT=$host bb.sv $REPO/sram_ip/groq_sram_ecc_secded.sv $REPO/sram_ip/groq_mem_agu.sv $rtl $slice;
      hierarchy -check -top groq_mem_slice;
      synth -top groq_mem_slice -flatten -noabc;
      select -assert-count $expected t:fakeram7_2048x39;
      stat;
      write_verilog -noattr slice$compact.v" >"slice$compact.stdout" 2>&1
    echo "SRAM_MASK_SLICE_PASS compact=$compact macros=$expected"
done
sha256sum --quiet -c "$out/inputs.sha256"
sha256sum bb.sv slice0.v slice1.v host_port >outputs.sha256
echo SRAM_MASK_PASS | tee result
