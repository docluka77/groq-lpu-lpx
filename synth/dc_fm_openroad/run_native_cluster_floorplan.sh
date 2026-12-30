#!/usr/bin/env bash
# Args: trimmed cluster netlist, new output, rows LEF, 4 abstract dirs (IMEM,
# CFG, default KV, kernel), then 8 LPU abstract dirs in chip order 0..7.
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
src=$(realpath "$1")
out=$(realpath -m "$2")
shift 2
test "$#" = 13
views=()
for dir in "$@";do views+=("$(realpath "$dir")");done
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD" OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
python3 -B "$F/native_cluster_lefs.py" lef "${views[@]}" >masters.json
python3 -B "$F/native_cluster_physical.py" "$src" parent.v >counts.json
sha256sum "$src" parent.v counts.json lef/*.lef masters.json \
    "$F"/{native_cluster_physical.py,native_cluster_lefs.py,native_cluster_floorplan.tcl,asap7_literal_ties.tcl} >inputs.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=16g --memory-swap=16g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$REPO:/repo:ro" \
    -v "$ASAP7_PDK:/asap7:ro" -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work \
    -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/native_cluster_floorplan.tcl' >openroad.log 2>&1
sha256sum --quiet -c inputs.sha256
grep -E '^CLUSTER_(LINK|FIXED)' openroad.log
grep -Fx CLUSTER_FLOORPLAN_DONE openroad.log
test -s cluster.v && test -s cluster.odb
if grep -q '^\[ERROR' openroad.log;then exit 1;fi
