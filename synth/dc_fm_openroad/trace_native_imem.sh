#!/usr/bin/env bash
# Short crossing diagnostic. A mismatch remains a failing exit status.
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd -P)
source "$flow/flow_env.sh"
input=$(realpath "${1:?IMEM parent route directory}")
out=$(realpath -m "${2:?new trace directory}")
taskset -pc "${OR_CPUS%%[,-]*}" "$$"
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD"
cp "$input/composed.v" .
python3 -B - "$REPO/uvm_tb/vcs/native_sram/tb_gate_imem.sv" <<'PY'
from pathlib import Path
import sys
s=Path(sys.argv[1]).read_text().replace('262144; i++','(2060*8); i++').replace('32768; i++','2052; i++')
s=s.replace('if ((row & 2047)==2047)', 'if ((row==3 && $test$plusargs("EARLY")) || (row==2047 && !$test$plusargs("SKIP")))')
s=s.replace('if (i!=32767 && (i & 2047)==2047)','if ((i==3 && $test$plusargs("EARLY")) || (i==2047 && !$test$plusargs("SKIP")))')
s=s.replace('if ({halt_o,valid_o,fault_o}', '$display("CROSS_OK");$finish;\n        if ({halt_o,valid_o,fault_o}')
s=s.replace('            if ({pc_o,valid_o', '''            if (i>=2045 || i<6) $display("DIAG %d pc=%h valid=%h halt=%h fault=%h slots=%h", i,pc_o,valid_o,halt_o,fault_o,slots_o[143:0]);
            if ({pc_o,valid_o''')
s=s.replace("    initial begin",'''    always @(dut.fetch) if (pc_o>=2045 && pc_o<2049)
        $display("TRANSIENT %t pc=%d rawX=%b op0=%b op1=%b op7=%b", $time,pc_o,$isunknown(dut.fetch),dut.fetch[139:136],dut.fetch[283:280],dut.fetch[1147:1144]);
    initial begin''')
s=s.replace('if (i>=2045 || i<6)', '''if (i>=2045) begin
                for (int z=0;z<8;z++)
                    $display("FETCH row=%d slot=%d match=%b x=%b",i+1,z,dut.fetch[z*144+:144]===pattern(i+1,z),$isunknown(dut.fetch[z*144+:144]));
            end
            if (i>=2045 || i<6)''')
Path('tb.sv').write_text(s)
PY
cells="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
models=("${cells}"_{AO,INVBUF,OA,SIMPLE}_RVT_TT_201020.v "${cells}_SEQ_RVT_TT_220101.v" "$ASAP7_PDK/verilog/fakeram7_2048x39.v")
vcs -full64 -sverilog -timescale=1ns/1ps -top tb_gate_imem -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" +define+NATIVE_ISSUE_PIPE +define+SYNTH_ASAP7_SRAM "${models[@]}" composed.v tb.sv >compile.log 2>&1
rc=0
./simv +NORMAL >NORMAL.log 2>&1 || rc=$?
grep -E 'FETCH row|ICU row|^CROSS|^Fatal:' NORMAL.log
test "$rc" = 0
grep -x CROSS_OK NORMAL.log
