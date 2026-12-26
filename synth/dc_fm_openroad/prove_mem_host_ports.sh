#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?new proof directory}")
mkdir "$out"
cd "$out"
src=("$REPO"/sram_ip/{groq_sram_ecc_secded,groq_mem_agu,groq_sram_macro_sp,groq_mem_slice}.sv
     "$REPO/formal/mem_host_ports_check.sv")
sha256sum "${src[@]}" "$REPO/formal/sram_mask_check.sv" >inputs.sha256
hostname
date -u
echo "PID $$ CPUs $OR_CPUS"
for mode in stream dual masked compact early early_masked early_compact; do
  host=1 compact=0 early=0 extra=() binding=""
  if [[ $mode == early* ]]; then early=1; fi
  case "$mode" in
    stream) host=0 ;;
    masked|compact|early_masked|early_compact)
      binding=-DSYNTH_ASAP7_SRAM
      [[ "$mode" == *masked ]] || compact=1
      # The wrapper requires a bound memory during elaboration. Its outputs
      # do not feed the properties at the input pins.
      sed -n '/^module fakeram7_2048x39 /,/^endmodule/p' "$REPO/formal/sram_mask_check.sv" >"$mode.ram.sv"
      extra=("$mode.ram.sv") ;;
  esac
  cat >"$mode.ys" <<YS
read_slang --single-unit -DSYNTHESIS $binding --top mem_host_ports_check -G HOST_PORT=$host -G COMPACT=$compact -G EARLY=$early ${extra[*]} ${src[*]}
prep -top mem_host_ports_check -flatten
memory_map
async2sync
opt -full
check -assert
sat -seq 1 -verify -prove control_error 0 -show-inputs -show-outputs
sat -seq 1 -verify -prove agu_error 0 -show-inputs -show-outputs
sat -seq 1 -verify -prove payload_error 0 -show-inputs -show-outputs
sat -seq 1 -set rst_n 0 -verify -prove read_error 0 -show-inputs -show-outputs
sat -seq 2 -prove-skip 1 -verify -prove read_error 0 -show-inputs -show-outputs
YS
  taskset -c "$OR_CPUS" yosys -m slang -s "$mode.ys" >"$mode.log" 2>&1
  test "$(grep -c '^SAT proof finished - no model found: SUCCESS' "$mode.log")" = 5
  echo "MEM_PORTS_PASS mode=$mode banks=4 macros=8 proofs=5"
done
sha256sum --quiet -c inputs.sha256
