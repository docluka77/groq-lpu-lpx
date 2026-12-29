#!/usr/bin/env bash
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd -P)
source "$flow/flow_env.sh"
im=$(realpath "${1:?original banked IMEM directory}")
slot=$(realpath "${2:?closed slot directory}")
src=$(realpath "${3:?prefetch parent root with mapped and parent subdirectories}")
out=$(realpath -m "${4:?new run root}")
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1 MAKEFLAGS=-j1
taskset -pc "${OR_CPUS%%[,-]*}" "$$"
mkdir "$out"
for stage in dump legal repair relegal clock post_cts;do
    ln -s "$src/parent/$stage" "$out/$stage"
done
mkdir "$out/route";cd "$out/route"
export TMPDIR="$PWD" TMP="$PWD" TEMP="$PWD" OR_IMEM_PREFETCH=1 OR_IMEM_DELAY=default
base="$src/parent/post_cts"
cp "$src/parent/route"/{slot.lef,slot_tt.lib,slot_ss.lib,metrics.tcl,parent.v} .
sed '/^switch -- /,$d' "$flow/native_sparse_imem.tcl" >eco.tcl
cat "$flow/native_imem_branch.tcl" >>eco.tcl
sha256sum "$base"/post_cts.{odb,sdc} "$PWD"/{eco.tcl,metrics.tcl} >base.sha256
docker run --rm --network none --cpuset-cpus="${OR_CPUS%%[,-]*}" --memory=10g --memory-swap=10g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$base:/base:ro" -v "$src/parent/route:/views:ro" \
    -v "$ASAP7_PDK:/asap7:ro" -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work \
    -e SNAPSHOT=post_cts -e OR_IMEM_PARENT=1 -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /work/eco.tcl' >openroad.log 2>&1
sha256sum --quiet -c base.sha256
python3 -B "$flow/native_imem_parent.py" "$im" "$slot" "$ASAP7_PDK" "$PWD" --prefetch-map "$src/mapped" --finish >parent.json
sha256sum parent.json "$slot/routed_netlist.v" >inputs.sha256
source "$flow/replay_native_imem.sh"
echo "IMEM_BRANCH_PASS"
python3 -B "$flow/native_imem_branch.py" "$src/parent/route" "$PWD" >verified.json
