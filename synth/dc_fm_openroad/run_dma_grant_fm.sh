#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh Formality output}")
export DMA_WIDTH=${2:?address width 3 (chip), 10 (native cluster) or 16 (default)}
case "$DMA_WIDTH" in 3|10|16) ;; *) exit 2 ;; esac
flow="$REPO/synth/dc_fm_openroad"
export FM_SCRIPT="$flow/fm_dma_grant.tcl"
base=f9de6f33725e59dfc5d2645d98a247b60c00d1b7
if [[ $DMA_WIDTH == 10 ]]; then
  # Native matrix hierarchy at the frozen UVM revision.
  base=9d0a1884aeca5e5c37eabda821c6b3fbcbeae5ba
fi
mkdir "$out"
mkdir "$out/ref" "$out/impl" "$out/scratch" "$out/fmwork"
export TMPDIR="$out/scratch" TEMP="$out/scratch" TMP="$out/scratch"
cd "$REPO"
for f in groq_pkg.sv groq_pcie_c2c_dma.sv; do
  git show "$base:rtl/$f" >"$out/ref/$f"
  cp "rtl/$f" "$out/impl/$f"
done
cmp "$out/ref/groq_pkg.sv" "$out/impl/groq_pkg.sv"
cd "$out"
{ date -u; hostname; echo "CPU $OR_CPUS PID $$ reference $base P_MEM_ADDR_W=$DMA_WIDTH"; } >host.log
sha256sum ref/*.sv impl/*.sv "$FM_SCRIPT" "$flow"/{fm_local.sh,flow_env.sh,run_dma_grant_fm.sh} >inputs.sha256
source "$flow/fm_local.sh"
if grep -E '^Error:' fm.log; then exit 1; fi
grep -x "DMA_GRANT_RTL_PASS width=$DMA_WIDTH" fm.log
grep '^Verification SUCCEEDED' fm.log
grep 'Passing compare points' fm.log
grep '^No unmatched points' unmatched.rpt
grep '^No failing compare points' failing.rpt
if [[ $DMA_WIDTH == 10 ]]; then
  grep -Eq '^Passing \(equivalent\) +0 +0 +0 +0 +485 +362 +0 +847 *$' fm.log
  grep -Eq '^  Unread +0 +0 +0 +0 +0 +236 +0 +236 *$' fm.log
fi
sha256sum --quiet -c inputs.sha256
sha256sum host.log inputs.sha256 fm.log matched.rpt unmatched.rpt passing.rpt failing.rpt >outputs.sha256
