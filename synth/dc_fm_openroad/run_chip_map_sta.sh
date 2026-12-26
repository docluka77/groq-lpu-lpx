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
# Optional low-memory path. Require the exact SDC from a validated run.
if [[ -n ${OR_REPLAY_SDC:-} ]]; then
  OR_REPLAY_SDC=$(realpath -e "$OR_REPLAY_SDC")
fi
mkdir "$OR_OUT"
cd "$OR_OUT"
{
  hostname
  date -u
  echo "PID $$ CPUs $OR_CPUS"
  if [[ -n ${OR_REPLAY_SDC:-} ]]; then
    echo "OpenSTA $(sta -version)"
  else
    openroad -version
  fi
  sha256sum "$OR_NETLIST" "$flow"/{chip_mxm_paths.py,openroad_pr.tcl,asap7_literal_ties.tcl} \
    "$ASAP7_PDK"/lib_unpacked/*_RVT_{TT,SS}_nldm*.lib
} > inputs.log
taskset -c "$OR_CPUS" python3 -B "$flow/chip_mxm_paths.py" --mapped "$OR_NETLIST" >targets.tcl
if [[ -n ${OR_REPLAY_SDC:-} ]]; then
  cp "$OR_REPLAY_SDC" map.sdc
fi
# Find the actual PC drivers rather than reusing instance IDs across maps.
taskset -c "$OR_CPUS" python3 -B - "$OR_NETLIST" "$flow" >>targets.tcl <<'PY'
from pathlib import Path
import re, sys
sys.path.insert(0, sys.argv[2])
from chip_io import emit_kv_targets
text = Path(sys.argv[1]).read_bytes()
sdc = Path("map.sdc")
emit_kv_targets(text, sdc if sdc.exists() else None)
drivers = re.findall(rb'\bINV\w+_ASAP7_75t_R (_\d+_) \(\s*\.A\([^)]+\),\s*'
                     rb'\.Y\(\\gen_superlane\[0\]\.pc_sl \[(\d+)\]\)', text)
pc = {int(idx): name.decode() + '/Y' for name, idx in drivers}
ids = [s*16+b for s in (4,6) for b in range(16)]
print('set mxm_pc [get_pins {' + ' '.join(pc[i] for i in ids) + '}]')
print('set pc101 [get_pins {' + pc[101] + '}]')
PY
# The registered row version retains the original PC probes and adds
# timing checks on both sides of the new register boundary.
if [[ ${OR_FETCH_ROWS:-0} == 1 ]]; then
  taskset -c "$OR_CPUS" python3 -B "$flow/chip_fetch_paths.py" "$OR_NETLIST" >>targets.tcl
fi
# Optional product launch decomposition. The regular seven searches are unchanged.
if [[ ${OR_BANK_ENDPOINTS:-0} == 1 ]]; then
  taskset -c "$OR_CPUS" python3 -B - "$OR_NETLIST" >>targets.tcl <<'PY'
from pathlib import Path
import re, sys
s = Path(sys.argv[1]).read_bytes()
names = []
for side in ('e', 'w'):
    pin = ('\\gen_superlane[0].u_lpu_core.mxm_' + side + '_active_bank_unused ').encode()
    neg, = re.findall(rb'INVx1_ASAP7_75t_R _\d+_ \(\s*\.A\((_\d+_)\),\s*\.Y\(' +
                      re.escape(pin) + rb'\)', s)
    inst, = re.findall(rb'DFFASRHQNx1_ASAP7_75t_R (_\d+_) \([^;]*?\.QN\(' + neg + rb'\)', s)
    names.append(inst.decode())
if len(set(names)) != 2:
    raise ValueError("Expected two weight bank selectors")
print("set banks [get_cells {" + " ".join(names) + "}]")
PY
  cat >>targets.tcl <<'TCL'
if {[llength $banks] != 2} {error "Missing MXM bank roots"}
foreach c {tt ss} {
    foreach delay {max min} {
        set prefix "$work/${c}_${delay}"
        if {$delay eq "min"} {
            report_checks -corner $c -path_delay min -to $prod -digits 4 -no_line_splits > ${prefix}_product_detail.rpt
        }
        report_checks -corner $c -path_delay $delay -to $prod -group_count 8192 -endpoint_count 1 -no_line_splits -format summary -digits 4 > ${prefix}_products.rpt
        report_checks -corner $c -path_delay $delay -from $banks -to $prod -group_count 8192 -endpoint_count 1 -no_line_splits -format summary -digits 4 > ${prefix}_banks.rpt
        report_checks -corner $c -path_delay $delay -from $banks -to $prod -fields {slew capacitance input_pin net} -digits 4 -no_line_splits > ${prefix}_bank_detail.rpt
    }
}
TCL
fi
# Optional independent recovery/removal and control-slew diagnostics.
if [[ ${OR_TREE_DIAGNOSTICS:-0} == 1 ]]; then
  cat >>targets.tcl <<'TCL'
# Tree diagnostics
set rst_driver [get_pins -of_objects [get_nets core_rst_n] -filter "direction == output"]
if {[llength $rst_driver] != 1} {error "Missing core reset source"}
foreach c {tt ss} {
    foreach delay {max min} {
        set prefix "$work/${c}_${delay}"
        report_checks -corner $c -path_delay $delay -path_group asynchronous -through $rst_driver -group_count 65536 -endpoint_count 1 -no_line_splits -format summary -digits 4 > ${prefix}_reset.rpt
        report_checks -corner $c -path_delay $delay -path_group asynchronous -through $rst_driver -fields {slew capacitance input_pin net} -digits 4 -no_line_splits > ${prefix}_reset_detail.rpt
    }
    report_checks -corner $c -path_delay max -from $mbist -fields {slew capacitance input_pin net} -digits 4 -no_line_splits > $work/${c}_mbist_detail.rpt
}
TCL
fi
if [[ ${OR_ALL_SYNC_RESETS:-0} == 1 ]]; then
  cat >>targets.tcl <<'TCL'
# Check every recovery/removal endpoint, including the AXI and AON domains.
foreach c {tt ss} {
    foreach delay {max min} {
        set prefix "$work/${c}_${delay}"
        report_checks -corner $c -path_delay $delay -path_group asynchronous -group_count 131072 -endpoint_count 1 -no_line_splits -format summary -digits 4 > ${prefix}_sync.rpt
        report_checks -corner $c -path_delay $delay -path_group asynchronous -fields {slew capacitance input_pin net} -digits 4 -no_line_splits > ${prefix}_sync_detail.rpt
    }
}
TCL
fi
sha256sum "$flow"/{run_chip_map_sta.sh,compare_chip_map_sta.py,compare_chip_trees.py,chip_pc_paths.py,chip_fetch_paths.py,chip_bank_select.py,chip_control_cones.py,chip_io.py,check_chip_grt.py} targets.tcl targets.json >checks.sha256
if [[ -n ${OR_REPLAY_SDC:-} ]]; then
  sha256sum "$flow/chip_standalone_sta.tcl" map.sdc >>checks.sha256
  taskset -c "$OR_CPUS" sta -no_init -threads 1 -exit "$flow/chip_standalone_sta.tcl" >sta.log 2>&1
  grep -x 'ASAP7_STANDALONE_STA_DONE' sta.log
else
  taskset -c "$OR_CPUS" openroad -no_init -exit "$flow/openroad_pr.tcl" >openroad.log 2>&1
  grep '^ASAP7_MAP_STA_DONE ' openroad.log
fi
for corner in tt ss; do
  for scope in pc101 pc telemetry mbist icu product reduce; do
    f="${corner}_${scope}.rpt"
    if [[ -s fetch.json && ( $scope == pc101 || $scope == pc ) ]] && grep -qx 'No paths found\.' "$f"; then
      echo "$corner $scope no direct path"
      continue
    fi
    grep -qx 'Path Group: core' "$f"
    grep -qx "Corner: $corner" "$f"
    echo "$corner $scope $(grep 'slack (' "$f" | head -1)"
  done
done

sha256sum --quiet -c checks.sha256
taskset -c "$OR_CPUS" python3 -B - "$flow" <<'PY'
import os, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from compare_chip_trees import products, resets, rows
from compare_chip_map_sta import read_run
_, run = read_run(Path("."))
for corner, scopes in run["paths"].items():
    for label, point in scopes.items():
        if label.startswith("kv_"):
            print(corner, label, point["slack_ps"], point["status"])
if os.getenv("OR_FETCH_ROWS") == "1":
    import json
    data = run["fetch"]
    Path("fetch_timing.json").write_text(json.dumps(data, indent=2) + "\n")
    print("ICU_ROW_REPORTS 64 capture pins, 6 APB outputs, 8192 products per corner")
if os.getenv("OR_BANK_ENDPOINTS") == "1":
    points = products(Path("."))
    print("MXM_PRODUCT_REPORTS", len(points), "sets of", len(points["ss_max_products"]))
if os.getenv("OR_TREE_DIAGNOSTICS") == "1":
    endpoints = rows(Path("tt_max_reset.rpt")).keys()
    if not endpoints or len(endpoints) >= 65536:
        raise ValueError("Empty or truncated recovery checks")
    resets(Path("."), endpoints)
    print("CORE_RESET_REPORTS", len(endpoints), "common endpoints")
PY
