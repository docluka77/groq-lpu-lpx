#!/usr/bin/env bash
# Keep the eight ECC blocks, specialize all fixed controls from the native KV caller.
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
u=$(realpath -m "${1:?new directory for KV synthesis and verification}")
mkdir "$u"
taskset -pc "${OR_CPUS%%[,-]*}" "$$"
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
export TMPDIR="$u" TMP="$u" TEMP="$u"
cd "$REPO"
p="$ASAP7_PDK/lib_unpacked";seq="$p/asap7sc7p5t_SEQ_RVT_TT_nldm_220123.lib";comb="$p/asap7_rvt_tt_comb.lib"
files="rtl/groq_pkg.sv sram_ip/groq_sram_macro_sp.sv sram_ip/groq_sram_ecc_secded.sv sram_ip/groq_mem_agu.sv sram_ip/groq_mem_slice.sv rtl/groq_native_kv.sv"
sha256sum $files "$F/asap7_dff_map_R.v" "$F/native_fakeram_bb.sv" "$seq" "$comb" >"$u/inputs.sha256"
cat >"$u/kv.ys" <<EOF
read_slang --single-unit --keep-hierarchy -j 1 -DSYNTHESIS -DSYNTH_ASAP7_SRAM -Irtl -Isram_ip --top groq_native_kv $F/native_fakeram_bb.sv $files
hierarchy -check -top groq_native_kv
setattr -mod -set keep_hierarchy 1 *groq_sram_ecc_secded*
flatten
synth -top groq_native_kv -noabc
dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01
techmap -map $F/asap7_dff_map_R.v
read_liberty -lib $seq
opt
abc -liberty $comb -D 2000
read_liberty -lib $comb
setundef -zero
clean -purge
insbuf -buf BUFx2_ASAP7_75t_R A Y
check -assert
select -assert-count 64 t:fakeram7_2048x39
select -clear
stat
write_verilog -noattr $u/kv.v
EOF
yosys -m slang -s "$u/kv.ys" >"$u/yosys.log" 2>&1
sha256sum --quiet -c "$u/inputs.sha256"
cd "$u"
test "$(grep -c '^  fakeram7_2048x39 ' kv.v)" = 64
test "$(grep -c '^module .*groq_sram_ecc_secded' kv.v)" = 8
if grep '^  assign ' kv.v;then exit 1;fi
echo "KV_DFF $(grep -c '^  DFF' kv.v)"
echo "KV_CELLS $(grep -c '^  .*_ASAP7_75t_R ' kv.v)"
mkdir gate;cd gate
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD"
cells="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
inputs=("${cells}"_{AO,INVBUF,OA,SIMPLE}_RVT_TT_201020.v "${cells}_SEQ_RVT_TT_220101.v" "$ASAP7_PDK/verilog/fakeram7_2048x39.v" "$u/kv.v" "$REPO/uvm_tb/vcs/native_sram/tb_gate_kv.sv")
sha256sum "${inputs[@]}" > inputs.sha256
vcs -full64 -sverilog -timescale=1ns/1ps -top tb_gate_kv -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" +define+SYNTH_ASAP7_SRAM "${inputs[@]}" > compile.log 2>&1
./simv > sim.log 2>&1
grep -Fx 'KV_GATE_PASS rows=512 writes=1536 reads=1536 bits=786432' sim.log
if grep -Ei '^(Fatal:|Error-|Error:|Assertion .*failed)|timing violation' sim.log;then exit 1;fi
rc=0;./simv +FLIP_WRITE > negative.log 2>&1 || rc=$?
test $rc -le 1;test "$(grep -c '^Fatal:' negative.log)" = 1
grep -F "KV mismatch pass=0 addr=0" negative.log
sha256sum --quiet -c inputs.sha256
(cd "$REPO";sha256sum --quiet -c "$u/inputs.sha256")
echo KV_SPECIALIZED_GATE_OK
