#!/usr/bin/env bash
# Regression contract for the two class.db test structures. This is not ATPG.
set -euo pipefail
root=$(realpath "${1:?specify the scan run directory}")
for top in groq_csr_ctrl groq_rst_sync; do
  cd "$root/$top"
  cells=854 points=1216 violations=0 serial=wdt_fault_o
  if [[ $top == groq_rst_sync ]]; then
    cells=2 points=3 violations=1 serial=test_so
    grep -Fq 'Clock raw_rst_n_i is connected to primary output rst_sync_n_o. (C17-1)' after.rpt
    echo "OPEN C17 on $top reset bypass. This is not a clean DFT DRC." >&2
  fi
  if grep -h '^Error:' dc.log fm.log; then exit 1; fi
  test "$(grep -c 'ScanLength ' scan.spf)" = 1
  grep -Eq "^ *ScanLength +$cells;" scan.spf
  grep -Fq 'ScanIn "test_si";' scan.spf
  grep -Fq "ScanOut \"$serial\";" scan.spf
  grep -Eq "^ *Total violations: +$violations *$" after.rpt
  grep -Eq "^ *0 out of $cells sequential cells have violations" after.rpt
  grep -Eq " +$cells cells are valid scan cells" after.rpt
  grep -q '^Verification SUCCEEDED' fm.log
  grep -Eq "^ *$points Passing compare points" fm.log
  grep -Fq '0(0) Unmatched reference(implementation) compare points' fm.log
  grep -Fq '1 Unmatched point (0 reference, 1 implementation)' unmatched.rpt
  grep -Fq "i:/WORK/$top/test_se" unmatched.rpt
  echo "$top cells=$cells drc=$violations passing=$points"
done
