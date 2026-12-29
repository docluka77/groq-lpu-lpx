#!/usr/bin/env bash
# Materialize a versioned experimental profile outside the working tree.
# Both the compiler and the accelerator must use the same issue convention.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/../../.." && pwd -P)
root=$(realpath -m "${1:?new profile directory}")
cd "$repo"
case "$root/" in "$repo/"*) echo "Select a new directory outside the source tree" >&2;exit 2;;esac
mkdir "$root"
export TMPDIR="$root" TEMP="$root" TMP="$root"
git archive HEAD -- 'rtl/*.sv' 'sram_ip/*.sv' 'compiler/*.py' 'arch_model/*.py' 'sw/*.py' \
    'uvm_tb/vcs/*.py' 'uvm_tb/vcs/native_layer/*.sv' 'uvm_tb/vcs/native_layer/*.f' \
    'uvm_tb/vcs/native_layer/*.txt' 'uvm_tb/vcs/native_layer/*.tsv' 'uvm_tb/vcs/native_layer/*.args' \
    uvm_tb/vcs/native_sram/{tb_gate_kv.sv,run_gate.sh} docs/full_layer_measured.json \
    'synth/dc_fm_openroad/*.py' 'synth/dc_fm_openroad/*.tcl' 'synth/dc_fm_openroad/*.sh' \
    'synth/dc_fm_openroad/*.sv' 'synth/dc_fm_openroad/*.v' |tar xf - -C "$root"
cd "$root"
check_profile() {
    python3 -B - "$here/sources.json" "$1" <<'PY'
from pathlib import Path
from hashlib import sha256
import json,sys
for name,record in json.loads(Path(sys.argv[1]).read_text()).items():
    if sha256(Path(name).read_bytes()).hexdigest()!=record[sys.argv[2]]:
        raise RuntimeError('unexpected '+sys.argv[2]+' source '+name)
PY
}
check_profile base
git apply --check --unidiff-zero "$here/schedule.patch"
git apply --unidiff-zero "$here/schedule.patch"
check_profile profile
echo "KV_PIPE_READY $root"
