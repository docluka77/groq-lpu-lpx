#!/usr/bin/env bash
# VIEWS contains nominal SG13 libraries. CORNERS contains SS/FF cells.
set -euo pipefail
: "${VIEWS:?absolute SG13 view directory}" "${CORNERS:?absolute SS/FF directory}"
mkdir "$1"
out=$(realpath "$1")
base=$(cd "$(dirname "$0")/../../../../" && pwd)
cd "$out"
: "${SRAM_CORNERS:?absolute SS/FF SRAM directory}"
L="$VIEWS/sg13g2_stdcell_typ_1p20V_25C.lib"
S="$VIEWS/RM_IHPSG13_1P_2048x64_c2_bm_bist_typ_1p20V_25C.lib"
sed -n '/^module RM_/,/input .*A_BIST_BM;/p' "$VIEWS"/RM*2048*.v >macro.sv
echo endmodule >>macro.sv
sed -i '1s/^/(* blackbox *) /' macro.sv
for block in store column;do
  opt=""
  case "$block" in
  store) top=groq_weight_store;src="macro.sv $base/rtl/groq_weight_store.sv";;
  column) top=weight_column;src="$base/uvm_tb/vcs/decode_pool/ppa/column.sv";;
  esac
  echo "$block $top"
  yosys -m slang -p "read_slang $opt --top $top $src; synth -flatten -noabc -top $top; read_liberty -lib -ignore_miss_dir -ignore_miss_func $L; dfflibmap -liberty $L; abc -liberty $L; clean; check -assert; stat -liberty $L -liberty $S; write_verilog -noattr -noexpr -nohex -nodec $block.v" >"$block.log" 2>&1
  grep 'Chip area' "$block.log"|tail -1
  if [ "$block" = store ];then
    python3 -B "$base/uvm_tb/vcs/decode_pool/ppa/pinbuf.py" store.v conditioned.v 3
    cmp -s store.v conditioned.v && exit 2
  fi
  for speed in ss tt ff;do
    BLOCK="$block" SPEED="$speed" sta -no_init -threads 1 -exit "$base/uvm_tb/vcs/decode_pool/ppa/delay.tcl" >"$block.$speed.log" 2>&1
    grep -q STA_DONE "$block.$speed.log"
    grep "^worst" "$block.$speed.log"
  done
done
