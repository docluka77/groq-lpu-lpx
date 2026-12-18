#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p "$1"
out=$(realpath "$1")

# Part A: 40-step proof of 32-credit II=1 retire_port + single-pass MXM snapshot lifetime
yosys -m slang -p "read_slang -DFORMAL -Irtl --top turbo_retire_contract rtl/groq_retire_port.sv formal/turbo_schedule/check.sv; prep -top turbo_retire_contract -flatten; async2sync; opt; dffunmap; opt_clean; check -assert; write_smt2 -wires $out/retire.smt2" > "$out/yosys_retire.log"
for prop in assert cover; do grep -q "yosys-smt2-$prop" "$out/retire.smt2"; done
for mode in '' -c; do
    timeout 120 yosys-smtbmc -s bitwuzla --noprogress -t 40 $mode -m turbo_retire_contract "$out/retire.smt2"
done

# Part B: 16-step proof of real groq_mem_slice dual-bank 1R+1W + SECDED ECC
yosys -m slang -p "read_slang -DFORMAL -Irtl -Isram_ip --top dual_bank_mem_contract sram_ip/groq_sram_ecc_secded.sv sram_ip/groq_sram_macro_sp.sv sram_ip/groq_mem_agu.sv sram_ip/groq_mem_slice.sv formal/turbo_schedule/check.sv; prep -top dual_bank_mem_contract -flatten; async2sync; opt; dffunmap; opt_clean; check -assert; write_smt2 -wires $out/mem.smt2" > "$out/yosys_mem.log"
for prop in assert cover; do grep -q "yosys-smt2-$prop" "$out/mem.smt2"; done
for mode in '' -c; do
    timeout 120 yosys-smtbmc -s bitwuzla --noprogress -t 16 $mode -m dual_bank_mem_contract "$out/mem.smt2"
done
