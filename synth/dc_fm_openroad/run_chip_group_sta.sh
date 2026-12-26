#!/usr/bin/env bash
# Full clock-group searches on a mapped single-lane chip, before placement.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow=$REPO/synth/dc_fm_openroad
OR_NETLIST=$(realpath -e "${1:?mapped Verilog}")
export OR_NETLIST
sdc=$(realpath -e "${2:?SDC from the paired chip map}")
out=$(realpath -m "${3:?fresh output directory}")
mkdir "$out"
cd "$out"
cp "$sdc" map.sdc
export OR_ASAP7_PDK=$ASAP7_PDK
export TMPDIR=$out/tmp TMP=$out/tmp TEMP=$out/tmp
mkdir "$TMPDIR"
{
  hostname
  date -u
  echo "PID $$ CPUs $OR_CPUS"
  echo "OpenSTA $(sta -version)"
} >host.log
sha256sum "$OR_NETLIST" map.sdc "$flow"/{chip_group_sta.tcl,run_chip_group_sta.sh} \
  "$ASAP7_PDK"/lib_unpacked/*_RVT_{TT,SS}_nldm*.lib >inputs.sha256
# The SDC includes the original async groups, inactive scan and reset cases,
# drivers, loads and both sets of port delays. Ignore dated write_sdc headers only.
test "$(sed '/^#/d' map.sdc | sha256sum | cut -d' ' -f1)" = 592dc3ffbb961e233de892052dbabfcb148f6a38ffbad0ba99a6e66fb2ba20a1
taskset -c "$OR_CPUS" sta -no_init -threads 1 -exit "$flow/chip_group_sta.tcl" >sta.log 2>&1
if grep -E '^Error[: ]' sta.log; then exit 1; fi
grep -x 'ASAP7_GROUP_STA_DONE' sta.log
sha256sum --quiet -c inputs.sha256
sha256sum *.rpt sta.log inputs.sha256 >reports.sha256
taskset -c "$OR_CPUS" python3 -B "$flow/check_chip_groups.py" "$out" >groups.json
sha256sum --quiet -c reports.sha256
