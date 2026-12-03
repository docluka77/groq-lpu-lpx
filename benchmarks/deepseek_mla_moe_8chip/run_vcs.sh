#!/usr/bin/env bash
# Run from a shell with VCS and Python/numpy available.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
mkdir -- "${1:?usage: run_vcs.sh NEW_OUTPUT_DIRECTORY}"
cd -- "$1"
python3 -B - "$here" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0,sys.argv[1])
from gen_deepseek_mla_moe_golden import export_all
export_all(str(Path.cwd()))
PY
sources=()
while read -r src; do
  case "$src" in
    +incdir+rtl|+incdir+sram_ip) sources+=("+incdir+$repo/${src#+incdir+}") ;;
    rtl/*.sv|sram_ip/*.sv) sources+=("$repo/$src") ;;
  esac
done < "$repo/uvm_tb/vcs/groq_pc_program/sources.f"
for module in groq_c2c_serdes_pcs groq_pcie_c2c_dma groq_dragonfly_8chip_cluster groq_mxfp8_nvfp4_dot_engine; do
  sources+=("$repo/rtl/$module.sv")
done
vcs -full64 -sverilog -timescale=1ns/1ps -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" \
    "${sources[@]}" "$here/tb_deepseek_mla_moe_8chip.sv" +define+VCS_MODEL_DRIVER \
    -top mla_moe_driver -o simv >compile.log 2>&1
timeout 300 ./simv >sim.log 2>&1
python3 -B - <<'PY'
import json
from pathlib import Path
r=json.loads(Path('rtl_execution_trace.json').read_text())
for field,expected in [('total_tensor_checks',704),('total_bit_errors',0),
                       ('ecc_double_err_count',0),('stream_mismatch_vs_ecc_dut',0),
                       ('pcs_crc16_injected_count',64),('pcs_nack_replay_count',64)]:
    if r[field]!=expected:
        raise SystemExit('%s=%s, expected %s' % (field,r[field],expected))
print('4 tokens x 8 chips, 704 comparisons, 0 bit errors')
PY
