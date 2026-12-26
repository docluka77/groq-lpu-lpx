#!/usr/bin/env bash
# Native OpenROAD comparison before placement, CTS or interconnect RC.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
OR_NETLIST=$(realpath -e "${1:?mapped chip Verilog}")
OR_OUT=$(realpath -m "${2:?fresh output directory}")
export OR_NETLIST OR_OUT OR_FLOW_DIR="$flow"
export OR_TECH=asap7 OR_TOP=groq_lpu_chip_top OR_PERIOD_NS=1.20 OR_UTIL=0.45
export OR_ASAP7_PDK="$ASAP7_PDK" OR_THREADS=1 OR_CHIP_MAP_STA=1 OR_SRAM_MACROS=0
mkdir "$OR_OUT"
cd "$OR_OUT"
{
  hostname
  date -u
  echo "PID $$ CPUs $OR_CPUS"
  openroad -version
  sha256sum "$OR_NETLIST" "$flow"/{chip_mxm_paths.py,openroad_pr.tcl,asap7_literal_ties.tcl} \
    "$ASAP7_PDK"/lib_unpacked/*_RVT_{TT,SS}_nldm*.lib
} > inputs.log
taskset -c "$OR_CPUS" python3 -B "$flow/chip_mxm_paths.py" --mapped "$OR_NETLIST" >targets.tcl
# Find the actual PC drivers rather than reusing instance IDs across maps.
taskset -c "$OR_CPUS" python3 -B - "$OR_NETLIST" >>targets.tcl <<'PY'
from pathlib import Path
import re, sys
text = Path(sys.argv[1]).read_bytes()
drivers = re.findall(rb'\bINV\w+_ASAP7_75t_R (_\d+_) \(\s*\.A\([^)]+\),\s*'
                     rb'\.Y\(\\gen_superlane\[0\]\.pc_sl \[(\d+)\]\)', text)
pc = {int(idx): name.decode() + '/Y' for name, idx in drivers}
ids = [s*16+b for s in (4,6) for b in range(16)]
print('set mxm_pc [get_pins {' + ' '.join(pc[i] for i in ids) + '}]')
print('set pc101 [get_pins {' + pc[101] + '}]')
PY
taskset -c "$OR_CPUS" openroad -no_init -exit "$flow/openroad_pr.tcl" >openroad.log 2>&1
grep '^ASAP7_MAP_STA_DONE ' openroad.log
for corner in tt ss; do
  for scope in pc101 pc telemetry mbist icu product reduce; do
    f="${corner}_${scope}.rpt"
    grep -qx 'Path Group: core' "$f"
    grep -qx "Corner: $corner" "$f"
    echo "$corner $scope $(grep 'slack (' "$f" | head -1)"
  done
done
