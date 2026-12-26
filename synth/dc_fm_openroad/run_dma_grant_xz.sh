#!/usr/bin/env bash
# Use the exact pair of cones previously accepted by prove_dma_grant.sh.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
proof=$(realpath -e "${1:?DMA proof directory}")
out=$(realpath -m "${2:?fresh VCS directory}")
mkdir "$out"
mkdir "$out/tmp"
export TMPDIR="$out/tmp" TEMP="$out/tmp" TMP="$out/tmp"
cd "$REPO"
sha256sum --quiet -c "$proof/source.sha256"
(cd "$proof";sha256sum --quiet -c inputs.sha256 outputs.sha256)
cmp "$proof/new.sv" rtl/groq_pcie_c2c_dma.sv
cmp "$proof/dma_grant_miter.sv" formal/dma_grant_miter.sv
cp "$proof"/{groq_pkg.sv,gold.sv,dut.sv,dma_grant_miter.sv} formal/dma_grant_xz.sv "$out/"
cd "$out"
{ date -u;hostname;echo "CPU $OR_CPUS PID $$";command -v vcs; } >host.log
sha256sum *.sv "$REPO/synth/dc_fm_openroad/run_dma_grant_xz.sh" >inputs.sha256
taskset -c "$OR_CPUS" vcs -full64 -sverilog -timescale=1ns/1ps groq_pkg.sv gold.sv dut.sv \
  dma_grant_miter.sv dma_grant_xz.sv -top tb_dma_grant_xz -o simv >build.log 2>&1
taskset -c "$OR_CPUS" ./simv >run.log 2>&1
sha256sum --quiet -c inputs.sha256
sha256sum inputs.sha256 host.log build.log run.log >outputs.sha256
grep -Fx 'DMA_GRANT_XZ_PASS binary=512 xz=261632 broadcast_writes=1 broadcast_stalls=30' run.log
