#!/usr/bin/env bash
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
db=$(realpath "$1")
top="$2"
out=$(realpath -m "$3")
base=$(dirname "$db")
name=$(basename "$db" .odb)
export OR_CPUS=${OR_CPUS%%[,-]*} OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD"
sha256sum "$db" "$F/native_physical_abstract.tcl" >inputs.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=9g --memory-swap=9g \
  --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$REPO:/repo:ro" \
  -v "$base:/base:ro" -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work \
  -e DB="$name" -e TOP="$top" -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
  ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/native_physical_abstract.tcl' >openroad.log 2>&1
sha256sum --quiet -c inputs.sha256
grep -F "NATIVE_ABSTRACT_DONE $top pins=" openroad.log
test -s block.lef
if grep -q '^\[ERROR' openroad.log;then exit 1;fi
