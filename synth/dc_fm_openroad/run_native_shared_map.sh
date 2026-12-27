#!/usr/bin/env bash
# Resume after the full native read_slang hierarchy checkpoint.
set -euo pipefail
F=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$F/flow_env.sh"
base=$(realpath "${1:?original native_cluster checkpoint directory}")
out=$(realpath -m "${2:?new output directory}")
mode=${3:-census}
[[ "$mode" == census || "$mode" == map ]] || exit 2
export OR_CPUS=${OR_CPUS%%,*} OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
top=groq_native_cluster
work=$out/native_cluster
test ! -e "$out"
test -s "$base/initial.il" && test -s "$base/initial.stat"
cd "$REPO"
sha256sum --quiet -c "$base/inputs.sha256"
mkdir -p "$work"
cp "$base/inputs.sha256" "$work/"
cd "$work"
sha256sum "$base/initial.il" "$base/initial.stat" "$F/native_rtlil_reuse.py" "$F/native_reuse_census.py" "$F/native_index_init.py" "$F/asap7_dff_map_R.v" > sources.sha256
python3 -B "$F/native_rtlil_reuse.py" "$base/initial.il" shares.il > shares.json
yosys -Q -T -l census.log -q -p "read_rtlil shares.il; hierarchy -check -top $top; tee -o shares.stat stat -top $top; opt_clean; check -assert; write_rtlil cleaned.il"
python3 -B "$F/native_reuse_census.py" "$base" "$work" > census.json
sha256sum --quiet -c sources.sha256
echo EXPANDED_STATS_MATCH
if [[ "$mode" == census ]]; then exit 0; fi
python3 -B "$F/native_index_init.py" cleaned.il comb.il "$REPO/rtl/groq_native_cluster.sv"
DFF_MAP="$F/asap7_dff_map_R.v"
SEQ_LIB="$ASAP7_PDK/lib_unpacked/asap7sc7p5t_SEQ_RVT_TT_nldm_220123.lib"
COMB_LIB="$ASAP7_PDK/lib_unpacked/asap7_rvt_tt_comb.lib"
yosys -Q -T -q -l synth.log -p "
read_rtlil comb.il; hierarchy -check -top $top
synth -top $top -noabc -run :fine
write_rtlil coarse.il
synth -top $top -noabc -run fine:
write_rtlil generic.il
dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01
techmap -map $DFF_MAP
opt
write_rtlil flops.il"
yosys -Q -T -q -l yosys.log -p "
read_rtlil flops.il
abc -liberty $COMB_LIB -D 2000
setundef -zero
clean -purge
tee -o mapped.stat stat -top $top -liberty $SEQ_LIB -liberty $COMB_LIB
write_rtlil mapped.il
write_verilog -noattr ${top}_mapped.v"
grep -Eq '^ +fakeram7_2048x39 +944( +[0-9.]+)? *$' mapped.stat
sha256sum ${top}_mapped.v mapped.il generic.il flops.il shares.il cleaned.il comb.il coarse.il > map.sha256
cd "$REPO"
sha256sum --quiet -c "$work/inputs.sha256"
echo HIER_MAP_DONE
