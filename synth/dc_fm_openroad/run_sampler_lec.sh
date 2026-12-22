#!/usr/bin/env bash
# Resume the RTL-to-DC check from a mapped sampler and its original SVF.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
dc=$(realpath "${1:?pass the sampler dc directory}")
out=$(realpath -m "${2:?pass a fresh verification directory}")
mkdir -p "$(dirname "$out")"
mkdir "$out"
cd "$out"
export FM_TOP=groq_spec_sampler_pipe
export FM_RTL_FILES="$REPO/rtl/groq_spec_decode_tree_sampler.sv $REPO/rtl/$FM_TOP.sv"
export FM_GATE_NETLIST="$dc/${FM_TOP}_dc.v" FM_SVF="$dc/$FM_TOP.svf"
export FM_OUT="$out/fm" FM_PARAMS="" FM_HIER_LEAF="" FM_LIB_MODE=dc_db OR_CPUS
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
flow="$REPO/synth/dc_fm_openroad"
sha256sum "$REPO/rtl/groq_spec_decode_tree_sampler.sv" "$REPO/rtl/$FM_TOP.sv" \
  "$FM_GATE_NETLIST" "$FM_SVF" "$flow/fm_equiv.tcl" > inputs.sha256
cmd=(taskset -c "$OR_CPUS" fm_shell -work_path "$out/fmwork" -f "$flow/fm_equiv.tcl")
if [[ -n ${GROQ_FM_LOCAL_IPV4:-} ]]; then
  # Opt in only on nodes whose own name resolves to a nonlocal address.
  # Project a corrected hostname in this process tree only.
  n=$(hostname)
  ip=$GROQ_FM_LOCAL_IPV4
  [[ $ip =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]
  [[ " $(hostname -I) " == *" $ip "* ]] || { echo "Address is not local" >&2; exit 1; }
  project_hosts() {
    awk -v ip="$ip" -v n="$n" 'BEGIN {print ip,n} {for(i=2;i<=NF;++i) if($i==n) next; print}' /etc/hosts
  }
  mkdir "$out/tmp"
  export TMPDIR="$out/tmp" TMP="$out/tmp" TEMP="$out/tmp"
  ns=(bwrap --ro-bind / / --dev /dev --proc /proc --bind "$out" "$out" --ro-bind-data 3 /etc/hosts)
  resolved=$("${ns[@]}" getent ahostsv4 "$n" 3< <(project_hosts) | awk 'NR==1{print $1}')
  test "$resolved" = "$ip"
  "${ns[@]}" "${cmd[@]}" 3< <(project_hosts) > fm.log 2>&1
else
  "${cmd[@]}" > fm.log 2>&1
fi
if grep '^Error:' fm.log; then exit 1; fi
grep '^Verification SUCCEEDED' fm.log
grep 'Passing compare points' fm.log
grep '^No unmatched points' fm/unmatched.rpt
grep -F '0(0) Unmatched reference(implementation) compare points' fm.log
