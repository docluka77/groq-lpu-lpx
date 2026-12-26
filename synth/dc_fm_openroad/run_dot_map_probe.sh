#!/usr/bin/env bash
# Standalone 16-lane predictive ASAP7 probe. No placement, routing, extracted RC,
# CTS, reset release checks or chip-level I/O context. Violations are reported.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
if (( $# != 2 )); then echo "usage: $0 RAW_DOT.sv FRESH_OUTPUT_DIRECTORY" >&2; exit 2; fi
flow=$REPO/synth/dc_fm_openroad
rtl=$(realpath -e "$1")
out=$(realpath -m "$2")
export ASAP7_PDK=$(realpath -e "$ASAP7_PDK")
lib=$ASAP7_PDK/lib_unpacked
comb=$lib/asap7_rvt_tt_comb.lib
seq=$lib/asap7sc7p5t_SEQ_RVT_TT_nldm_220123.lib
top=groq_mxfp8_nvfp4_dot_engine
cpu=${OR_CPUS%%[,-]*}
[[ $cpu =~ ^[0-9]+$ ]]
taskset -pc "$cpu" $$ >/dev/null
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
mkdir "$out"
cd "$out"
mkdir tmp
export TMPDIR=$out/tmp TMP=$out/tmp TEMP=$out/tmp
{
  hostname
  date -u
  ps -p $$ -o pid,pgid,lstart
  echo "CPU $cpu, predictive ASAP7 DOT pre-placement only"
  yosys -V
  sta -version
} | tee host.log
cp "$rtl" dot.sv
cmp "$rtl" dot.sv
cat >map.ys <<YS
read_slang --single-unit --keep-hierarchy -DSYNTHESIS --top $top -G P_LANES=16 dot.sv
hierarchy -check -top $top
synth -top $top -noabc
dfflegalize -cell \$_DFF_P_ 01 -cell \$_DFF_PN0_ 01 -cell \$_DFF_PN1_ 01
techmap -map $flow/asap7_dff_map_R.v
opt
abc -liberty $comb -D 1200
flatten
setundef -zero
clean -purge
stat -liberty $seq -liberty $comb
write_verilog -noattr mapped.v
YS
cat >area.ys <<YS
read_verilog buffered.v
stat -top $top -liberty $seq -liberty $comb
YS
sha256sum "$rtl" dot.sv map.ys area.ys "$comb" "$lib"/*_RVT_{TT,SS}_nldm*.lib \
  "$flow"/{run_dot_map_probe.sh,dot_map_probe.tcl,dot_map_buffers.py,flow_env.sh,asap7_dff_map_R.v} \
  "$flow"/{chip_nim_cone,insert_chip_trees,chip_bank_select,check_chip_groups,check_chip_grt,chip_io}.py >inputs.sha256
taskset -c "$cpu" yosys -m slang -q -l yosys.log -s map.ys >synthesis.log 2>&1
taskset -c "$cpu" python3 -B "$flow/dot_map_buffers.py" mapped.v buffered.v >buffers.json
sha256sum mapped.v buffered.v buffers.json >mapped.sha256
taskset -c "$cpu" yosys -q -l area.log -s area.ys >area.console 2>&1
taskset -c "$cpu" sta -no_init -threads 1 -exit "$flow/dot_map_probe.tcl" >sta.log 2>&1
if grep -E '^Error[: ]' sta.log; then exit 1; fi
grep -x DOT_PROBE_STA_DONE sta.log
grep -Eq '^ +time 1ps$' sta.log
sha256sum --quiet -c inputs.sha256 mapped.sha256
taskset -c "$cpu" python3 -B - "$flow" <<'PY' | tee metrics.json
from pathlib import Path
import json, re, sys
sys.path.insert(0, sys.argv[1])
from check_chip_groups import read_points, check_worst, electrical


def area(name):
    text = Path(name).read_text()
    matches = re.findall(r"Chip area for module .*?:\s*([0-9.]+)", text)
    if not matches or "unknown area" in text.lower() or float(matches[-1]) <= 0:
        raise ValueError(f"Missing area in {name}")
    return float(matches[-1])


trees = json.loads(Path("buffers.json").read_text())
result = dict(scope="ASAP7 DOT only, pre-placement, ideal clock, inactive reset, no wire RC",
              period_ps=1200, data_delay_ps=120, mapped_area_um2=area("yosys.log"),
              buffered_area_um2=area("area.log"), inserted_buffers=trees["inserted"],
              coverage=Path("coverage.rpt").read_text().splitlines())
if trees["inserted"] and result["buffered_area_um2"] <= result["mapped_area_um2"]:
    raise ValueError("Buffer area missing")
ends = None
for c in ("tt", "ss"):
    row = result[c] = {}
    for d, label in (("max", "setup"), ("min", "hold")):
        with open(f"{c}_{d}_endpoints.rpt") as f:
            points = read_points(f)
        if ends is not None and ends != set(points):
            raise ValueError("DOT endpoint sets differ")
        ends = set(points)
        row[label] = check_worst(Path(f"{c}_{d}.rpt").read_text(), c, "core", d, points)
    for key in ("max_slew", "max_capacitance"):
        row[key+"_violations"] = electrical(Path("."), f"{c}_{key}")
print(json.dumps(result, indent=2))
PY
sha256sum *.rpt map.sdc metrics.json *.log inputs.sha256 mapped.sha256 >reports.sha256
echo DOT_MAP_PROBE_DONE
