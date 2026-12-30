#!/usr/bin/env bash
set -euo pipefail
F=$(cd "$(dirname "$0")" && pwd -P)
source "$F/flow_env.sh"
base=$(realpath "$1")
mem=$(realpath "$2")
mxm=$(realpath "$3")
out=$(realpath -m "$4")
taskset -pc "$OR_CPUS" "$$"
mkdir "$out";cd "$out"
export TMPDIR="$PWD" TEMP="$PWD" TMP="$PWD" OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
(cd "$base";sha256sum --quiet -c inputs.sha256)
cmp "$base/metrics.tcl" <(sed -n '/^puts "=== OR_METRICS_BEGIN /,$p' "$F/openroad_pr.tcl")
grep -Fxq 'LPU_SAVED post_cts' "$base/openroad.log"
for lib in "$mem"/groq_native_lmem_{tt,ss}.lib "$mxm"/mxm_{tt,ss}.lib;do
    grep -Fxq "$(sha256sum "$lib")" "$base/inputs.sha256"
done
cp "$base/metrics.tcl" .
cp "$F/native_lpu_resume.tcl" run.tcl
sha256sum "$base"/post_cts.{odb,sdc} "$mem"/groq_native_lmem_{tt,ss}.lib \
    "$mxm"/mxm_{tt,ss}.lib run.tcl metrics.tcl >inputs.sha256
docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=18g --memory-swap=18g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$base:/base:ro" \
    -v "$mem:/mem:ro" -v "$mxm:/mxm:ro" -v "$ASAP7_PDK:/asap7:ro" \
    -v "$PWD:/work" -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
    ubuntu:22.04 bash -lc 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && openroad -no_init -exit /work/run.tcl' >openroad.log 2>&1
sha256sum --quiet -c inputs.sha256
grep -Fx 'OPENROAD_DONE top=groq_native_lpu tech=asap7' openroad.log
grep 'slack (' openroad.log
if grep -Eq '^\[ERROR|ORD-2011|GRT-0026|Missing route to pin' openroad.log;then exit 1;fi
