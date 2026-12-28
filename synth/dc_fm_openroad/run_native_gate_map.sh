#!/usr/bin/env bash
# Map the full native hierarchy one partition at a time, with exact interface checks.
set -euo pipefail
F=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$F/flow_env.sh"
base=$(realpath "${1:?aligned.il checkpoint directory}")
out=$(realpath -m "${2:?new output directory}")
export OR_CPUS=${OR_CPUS%%,*} OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
ulimit -v 14680064
ulimit -c 0
cd "$REPO"
sha256sum --quiet -c "$base/inputs.sha256"
(cd "$base"; sha256sum --quiet -c align.sha256)
test ! -e "$out"
mkdir -p "$out"
cd "$out"
cp "$base/inputs.sha256" .
mkdir tmp
export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp"
sha256sum "$base/aligned.il" "$F"/native_map_{split,divider,audit}.py "$F/asap7_dff_map_R.v" > sources.sha256
ln -s "$base/aligned.il" aligned.il
nice -n 10 yosys -Q -T -q -l synth.log -p '
read_rtlil aligned.il; hierarchy -check -top groq_native_cluster; check -assert
tee -o aligned.stat stat -top groq_native_cluster
techmap -dont_map $div -dont_map $macc_v2 -dont_map $alu
opt -fast
write_rtlil logic.il
tee -o logic.stat stat -top groq_native_cluster'
sha256sum logic.il logic.stat > logic.sha256
python3 -B "$F/native_map_split.py" logic.il .
python3 -B "$F/native_map_divider.py"
set -- g[0-9][0-9]
test "$#" -eq 18
export SEQ_LIB="$ASAP7_PDK/lib_unpacked/asap7sc7p5t_SEQ_RVT_TT_nldm_220123.lib"
export COMB_LIB="$ASAP7_PDK/lib_unpacked/asap7_rvt_tt_comb.lib"
export DFF_MAP="$F/asap7_dff_map_R.v"
stage=$PWD
for group in "$@";do
   cd "$stage/$group"
   test ! -e done.sha256
   echo "MAP_BEGIN $group $(date +%T)"
   uptime;free -h;vmstat 1 2|tail -1
   awk '$1>=51.2 {exit 1}' /proc/loadavg
   test "$(awk '/MemAvailable/ {print $2}' /proc/meminfo)" -gt 14300000
   ulimit -v 14680064;ulimit -c 0
   mkdir tmp
   export TMPDIR="$PWD/tmp" TMP="$PWD/tmp" TEMP="$PWD/tmp"
   nice -n 10 yosys -Q -T -l synth.log -q -p "
      read_rtlil in.il
      check -assert
      techmap; opt -fast
      write_rtlil generic.il
      dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01
      techmap -map $DFF_MAP
      read_liberty -lib $SEQ_LIB
      opt
      write_rtlil flops.il"
   abc_mode=-fast
   if [[ $group == g00 ]]; then abc_mode=""; fi
   nice -n 10 yosys -Q -T -l yosys.log -q -p "
      read_rtlil flops.il
      abc $abc_mode -liberty $COMB_LIB -D 2000
      read_liberty -lib $COMB_LIB
      setundef -zero
      clean -purge
      check -assert
      tee -o mapped.stat stat
      write_rtlil mapped.il
      write_verilog -noattr mapped.v"
   test -s mapped.v
   sha256sum in.il generic.il flops.il mapped.il mapped.v mapped.stat > done.sha256
   echo "MAP_DONE $group $(date +%T)"
done
cd "$out"
export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp"
sha256sum --quiet -c sources.sha256 logic.sha256
python3 -B -u "$F/native_map_audit.py" .
sha256sum groq_native_cluster_mapped.v gates.json parts.json > map.sha256
cd "$REPO"
sha256sum --quiet -c "$out/inputs.sha256"
echo NATIVE_MAP_VALIDATED
