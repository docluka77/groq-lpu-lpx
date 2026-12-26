#!/usr/bin/env bash
# Sequential comparison of the two complete 8-slice, 8-entry stores.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
out=$(realpath -m "${1:?fresh proof directory}")
mkdir "$out"
cd "$out"
ref=85e3894b28442aef0f9022a5306a313621afb894
git -C "$REPO" show "$ref:rtl/groq_lpu_imem.sv" > original.sv
git -C "$REPO" show "$ref:rtl/groq_pkg.sv" | cmp "$REPO/rtl/groq_pkg.sv" -
ln -s "$REPO/rtl" rtl
sha256sum original.sv rtl/{groq_pkg,groq_lpu_imem}.sv >inputs.sha256
cat >proof.ys <<'YS'
read_slang --single-unit --top groq_lpu_imem -G P_DEPTH=8 -Irtl rtl/groq_pkg.sv original.sv
prep -top groq_lpu_imem -flatten
memory_map
opt_clean
rename groq_lpu_imem orig
design -stash ref
read_slang --single-unit --top groq_lpu_imem -G P_DEPTH=8 -Irtl rtl/groq_pkg.sv rtl/groq_lpu_imem.sv
prep -top groq_lpu_imem -flatten
memory_map
opt_clean
# With the registered sideband disabled its new input must be unused.
# Remove its port flag and require that no undriven load survives.
select -assert-count 1 groq_lpu_imem/w:pc_row_i
delete -input groq_lpu_imem/w:pc_row_i
opt_clean
check -assert
design -copy-from ref orig
equiv_make orig groq_lpu_imem equiv
hierarchy -top equiv
async2sync
opt_clean
equiv_simple -short
equiv_induct -seq 2
equiv_status -assert
YS
taskset -c "$OR_CPUS" yosys -m slang -s proof.ys >proof.log 2>&1
grep 'Equivalence successfully proven' proof.log
sha256sum --quiet -c inputs.sha256
