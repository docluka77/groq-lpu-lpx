#!/usr/bin/env bash
set -euo pipefail
flow=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
source "$flow/flow_env.sh"
base=f9de6f33725e59dfc5d2645d98a247b60c00d1b7
out=$(realpath -m "${1:?fresh proof directory}")
mkdir "$out"
cd "$out"
mkdir scratch
export TMPDIR="$out/scratch" TMP="$out/scratch" TEMP="$out/scratch"
{ hostname;date -u;echo "reference $base CPU $OR_CPUS";yosys -V;sby --version; } >host.log
for name in groq_rst_sync.sv groq_async_fifo_cdc.sv groq_axis_dma_bridge.sv; do
    cp "$REPO/rtl/$name" .
    git -C "$REPO" show "$base:rtl/$name" > "base_$name"
    if [[ $name != groq_axis_dma_bridge.sv ]]; then cmp "base_$name" "$name"; fi
done
echo 'ad8847b97ad5ab6699cc46ed9be837cb60491a914ea0d90383653182ae1dcc83  base_groq_axis_dma_bridge.sv' | sha256sum --quiet -c -
sed -e 's/GROQ_AXIS_DMA_BRIDGE_SV/BRIDGE_REFERENCE_SV/g' -e 's/groq_axis_dma_bridge/bridge_reference/g' base_groq_axis_dma_bridge.sv >gold.sv
formal="$REPO/formal/axis_dma_bridge"
cp "$formal"/axis_bridge_equiv.{sv,sby} .
sed 's/axis_fifo_parity proof/axis_bridge_equiv proof/' "$formal/axis_fifo_env.sv" >env.sv
grep -q 'axis_bridge_equiv proof' env.sv
sha256sum "$flow/prove_axis_bridge_equiv.sh" "$formal/axis_fifo_env.sv" *.sv *.sby >inputs.sha256
taskset -c "$OR_CPUS" sby -j 1 axis_bridge_equiv.sby >proof.log 2>&1
sha256sum --quiet -c inputs.sha256
for kind in sync async; do
    dir=axis_bridge_equiv_$kind
    grep -q '^PASS' "$dir/status"
    grep -q 'successful proof by k-induction' "$dir/logfile.txt"
done
sha256sum inputs.sha256 host.log proof.log axis_bridge_equiv_{sync,async}/{logfile.txt,status} >results.sha256
echo AXIS_BRIDGE_EQUIV_PASS
