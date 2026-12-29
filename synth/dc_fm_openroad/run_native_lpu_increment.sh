#!/usr/bin/env bash
# Continue the arithmetic proof in a fresh directory and retain both reports.
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd -P)
source "$flow/flow_env.sh"
out=$(realpath -m "${1:?fresh output}")
base=$(realpath "${2:?earlier cuts}")
inventory=$(realpath "${3:?uncut inventory}")
OR_CPUS=${OR_CPUS%%[,-]*}
export OR_CPUS OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -pc "$OR_CPUS" "$$"
for directory in "$base" "$inventory"; do
    (cd "$directory"; sha256sum --quiet -c inputs.sha256)
done
grep -qx 'Verification INCONCLUSIVE' "$base/complete_status.rpt"
mkdir "$out";cd "$out"
cp "$base/fmwork/formality_auto.fss" saved.fss
cp "$base/pre_match_boxes.rpt" .
export FM_SCRIPT="$out/increment.tcl"
cp "$flow/native_lpu_increment.tcl" "$FM_SCRIPT"
sha256sum saved.fss "$FM_SCRIPT" "$base/fm.log" "$base/complete_status.rpt" >inputs.sha256
if [[ ${NATIVE_PREPARE_ONLY:-0} == 1 ]];then echo PREPARED_ONLY;exit 0;fi
rc=0
source "$flow/fm_local.sh" || rc=$?
sha256sum --quiet -c inputs.sha256
python3 -B "$flow/native_lpu_arithmetic.py" --base "$inventory" --resume-from "$base" > checked.json
test "$rc" = 0
echo LPU_INCREMENT_PASS
