#!/usr/bin/env bash
# Report test-rule violations separately from functional equivalence.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
export REPO
: "${GROQ_SYN_ROOT:?Set GROQ_SYN_ROOT to your DC root}"
export GROQ_SYN_ROOT
flow="$REPO/synth/dc_fm_openroad"
out=$(realpath -m "${1:-$GROQ_RUNS/scan-$(date +%Y%m%d-%H%M%S)}")
mkdir -p "$(dirname "$out")"
mkdir "$out"
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
for top in groq_csr_ctrl groq_rst_sync; do
  mkdir "$out/$top"
  cd "$out/$top"
  export SCAN_TOP="$top" SCAN_FILES="$REPO/rtl/$top.sv"
  if [[ $top == groq_csr_ctrl ]]; then SCAN_FILES="$REPO/rtl/groq_pkg.sv $SCAN_FILES"; fi
  taskset -c "$OR_CPUS" dc_shell -f "$flow/scan_class.tcl" > dc.log 2>&1
  if grep -q '^Error:' dc.log; then grep '^Error:' dc.log >&2; exit 1; fi
  echo "$top"
  grep -E 'ScanLength +[1-9][0-9]*;' scan.spf
  grep -E 'Total violations|valid scan cells|TEST-123|TEST-124|\(C17\)' after.rpt
  grep -Eq '[1-9][0-9]* cells are valid scan cells' after.rpt
  grep -Eq '^ *0 out of [0-9]+ sequential cells have violations' after.rpt
  taskset -c "$OR_CPUS" fm_shell -work_path fmwork -f "$flow/scan_fm.tcl" > fm.log 2>&1
  if grep -q '^Error:' fm.log; then grep '^Error:' fm.log >&2; exit 1; fi
  grep '^Verification SUCCEEDED' fm.log
  grep 'Passing compare points' fm.log
done
bash "$flow/check_scan_class.sh" "$out"
echo "Scan experiments complete. Review each after.rpt and unmatched.rpt before signoff."
