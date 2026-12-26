#!/usr/bin/env bash
# Compare every enabled ICU output to the eight-row map source, including masks.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?new proof directory}")
ref=d9d2b815adb424028f51ebe9be19f056117c045c
mkdir "$out"
cd "$out"
ln -s "$REPO/rtl" rtl
git -C "$REPO" show "$ref:rtl/groq_icu_slice.sv" >mapped_icu.sv
sha256sum mapped_icu.sv rtl/groq_icu_slice.sv rtl/groq_pkg.sv >sources.sha256
sed 's/groq_icu_slice/base_icu_slice/g' mapped_icu.sv >base_icu_slice.sv
cat >enabled.ys <<'YS'
read_slang --single-unit --top base_icu_slice -G P_PC_ROW=1 -Irtl rtl/groq_pkg.sv base_icu_slice.sv
prep -top base_icu_slice -flatten
memory_map
opt_clean
select -assert-count 1 base_icu_slice/w:pc_row_o
design -stash ref
read_slang --single-unit --top groq_icu_slice -G P_PC_ROW=1 -Irtl rtl/groq_pkg.sv rtl/groq_icu_slice.sv
prep -top groq_icu_slice -flatten
memory_map
opt_clean
select -assert-count 1 groq_icu_slice/w:pc_row_o
design -copy-from ref base_icu_slice
equiv_make base_icu_slice groq_icu_slice equiv
hierarchy -top equiv
async2sync
opt_clean
equiv_simple
equiv_induct -seq 3
equiv_status -assert
YS
taskset -c "$OR_CPUS" yosys -m slang -s enabled.ys >enabled.log 2>&1
grep -E 'are proven and 0 are unproven|Equivalence successfully proven' enabled.log
sha256sum --quiet -c sources.sha256
