#!/usr/bin/env bash
# Exercise the macro-pin oracle using isolated changes to a private source copy.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh output directory}")
mkdir "$out"
cd "$out"
src=("$REPO"/sram_ip/{groq_sram_ecc_secded,groq_mem_agu,groq_sram_macro_sp}.sv)
mem=$REPO/sram_ip/groq_mem_slice.sv
miter=$REPO/formal/mem_host_ports_check.sv
sha256sum "${src[@]}" "$mem" "$miter" >inputs.sha256
hostname
date -u
echo "PID $$ CPUs $OR_CPUS"
probe() {
  local id=$1 pin=$2 old=$3 new=$4
  python3 -B - "$mem" "$id.sv" "$old" "$new" <<'PY'
from pathlib import Path
import sys
src, target, old, new = sys.argv[1:]
text = Path(src).read_text()
if text.count(old) != 1 or new == old:
    raise ValueError("Mutation site missing or ambiguous")
Path(target).write_text(text.replace(old, new))
PY
  cat >"$id.ys" <<YS
read_slang --single-unit -DSYNTHESIS --top mem_host_ports_check -G HOST_PORT=1 -G EARLY=1 ${src[*]} $id.sv $miter
prep -top mem_host_ports_check -flatten
memory_map
async2sync
opt -full
check -assert
sat -seq 1 -prove $pin 0 -show-inputs -show-outputs -dump_json $id.json
YS
  taskset -c "$OR_CPUS" yosys -m slang -s "$id.ys" >"$id.log" 2>&1
  grep -q '^SAT proof finished - model found: FAIL' "$id.log"
  test -s "$id.json"
  echo "MEM_OFFER_WITNESS $id $pin"
}
probe early_commit control_error 'stream_in_valid && stream_bank_match' 'stream_in_offer && stream_bank_match'
probe omit_stream control_error 'select_write_addr && stream_bank_match' "1'b0"
probe omit_host control_error 'host_hit ? host_wr_addr :' "1'b0 ? host_wr_addr :"
probe early_step agu_error 'stream_in_valid && wr_agu_use' 'stream_in_offer && wr_agu_use'
probe wrong_repair control_error '.repair_addr (bank_repair_addr)' '.repair_addr (~bank_repair_addr)'
sha256sum --quiet -c inputs.sha256
