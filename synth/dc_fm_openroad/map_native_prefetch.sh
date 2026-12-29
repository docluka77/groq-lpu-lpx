#!/usr/bin/env bash
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd -P)
source "$flow/flow_env.sh"
out=$(realpath -m "${1:?new working directory}")
mkdir "$out"; cd "$out"
export TMPDIR="$PWD"
rtl="$REPO/rtl"
echo "21a01dc244d6ba994565c44af449275d6dddb42658e58d102b86bea6d640a420  $rtl/groq_banked_sram.sv" |sha256sum -c
lib="$ASAP7_PDK/lib_unpacked"
seq="$lib/asap7sc7p5t_SEQ_RVT_TT_nldm_220123.lib"
comb="$lib/asap7_rvt_tt_comb.lib"
sha256sum "$rtl"/groq_{native_imem,pkg,banked_sram}.sv "$flow/asap7_dff_map_R.v" "$seq" "$comb" >map.sha256
# Use the exact bank interface for W=144 AW=15. Its internal logic is routed separately.
python3 -B - "$rtl" <<'PY'
from pathlib import Path
import sys
r=Path(sys.argv[1])
s=(r/'groq_native_imem.sv').read_text()
pat='groq_banked_sram #(.W(144),.AW(15)) bank('
assert s.count(pat)==1
s=s.replace(pat,'groq_native_slot bank(')
h=(r/'groq_banked_sram.sv').read_text().split('module groq_banked_sram ',1)[1].split(');',1)[0]
assert h.startswith('#(parameter int W=144, AW=11)(')
h=h.split(')(',1)[1].replace('AW-1','14').replace('W-1','143')
Path('parent.sv').write_text('(* blackbox *) module groq_native_slot ('+h+');\nendmodule\n'+s)
PY
cat >map.ys <<EOF
read_slang --single-unit --keep-hierarchy -j 1 --top groq_native_imem -I$rtl -DSYNTHESIS -DSYNTH_ASAP7_SRAM -DGROQ_BANKED_SRAM_SV $rtl/groq_pkg.sv parent.sv
synth -top groq_native_imem -noabc
dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01
techmap -map $flow/asap7_dff_map_R.v
read_liberty -lib $seq
opt
abc -liberty $comb -D 2000
read_liberty -lib $comb
setundef -zero
clean -purge
insbuf -buf BUFx2_ASAP7_75t_R A Y
check -assert
stat
write_verilog -noattr parent.v
EOF
yosys -m slang -s map.ys >map.log 2>&1
test "$(grep -c '^  groq_native_slot ' parent.v)" = 8
sha256sum --quiet -c map.sha256
sha256sum map.ys parent.sv parent.v >>map.sha256
grep -c '^  DFF' parent.v
grep -E 'Warning|groq_native_slot' map.log|tail -6
