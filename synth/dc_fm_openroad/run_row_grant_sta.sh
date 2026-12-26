#!/usr/bin/env bash
# Select directed examples from an existing exhaustive core endpoint search.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow=$REPO/synth/dc_fm_openroad
export OR_NETLIST=$(realpath -e "${1:?mapped chip Verilog}")
groups=$(realpath -e "${2:?completed clock-group report directory}")
out=$(realpath -m "${3:?fresh output directory}")
export OR_ASAP7_PDK=$ASAP7_PDK
mkdir "$out"
cd "$out"
mkdir tmp
export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp"
cp "$groups/map.sdc" map.sdc
{ hostname; date -u; echo "PID $$ CPUs $OR_CPUS"; sta -version; } >host.log
sha256sum "$OR_NETLIST" map.sdc "$groups"/{groups.json,inputs.sha256,reports.sha256} \
  "$flow"/{check_chip_groups.py,group_chip_slacks.py,row_grant_paths.py,row_grant_sta.tcl,run_row_grant_sta.sh} \
  "$ASAP7_PDK"/lib_unpacked/*_RVT_{TT,SS}_nldm*.lib >inputs.sha256
# Check that the Liberty files, mapped chip and SDC match the original search.
python3 -B - "$groups/groups.json" <<'PY'
import json, sys
from pathlib import Path
g=json.loads(Path(sys.argv[1]).read_text())
m={Path(f).name:h for h,f in (line.split("  ",1) for line in Path("inputs.sha256").read_text().splitlines())}
assert m["groq_lpu_chip_top_mapped.v"]==g["mapped_sha256"]
libs={k:v for k,v in g["inputs"].items() if k.endswith(".lib")}
assert len(libs)==10 and all(m[k]==v for k,v in libs.items())
PY
taskset -c "$OR_CPUS" python3 -B "$flow/row_grant_paths.py" "$OR_NETLIST" "$groups"
sha256sum targets.tcl selection.json >selection.sha256
taskset -c "$OR_CPUS" sta -no_init -threads 1 -exit "$flow/row_grant_sta.tcl" >sta.log 2>&1
taskset -c "$OR_CPUS" python3 -B "$flow/row_grant_paths.py" --validate
sha256sum --quiet -c inputs.sha256 selection.sha256
sha256sum *.rpt inputs.sha256 selection.sha256 row_paths.json sta.log host.log >reports.sha256
echo 'ROW_GRANT_PASS'
