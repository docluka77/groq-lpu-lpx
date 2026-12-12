#!/usr/bin/env bash
# Elaborate the same design hierarchy and memory models as cluster_auto.
set -euo pipefail
cd "$(dirname "$0")/../.."
files=$(grep -E '^(rtl|sram_ip)/' uvm_tb/vcs/cluster_auto/sources.f | tr '\n' ' ')
case "$*" in
    "") hierarchy_flag=--keep-hierarchy; cleanup='' ;;
    --flat) hierarchy_flag=''; cleanup='opt_clean;' ;;
    *) echo "usage: $0 [--flat]" >&2; exit 2 ;;
esac
yosys -t -m slang -p "read_slang --unroll-limit=100000 --single-unit $hierarchy_flag --ignore-initial --top groq_causal_block -Irtl -Isram_ip $files; hierarchy -check -top groq_causal_block; $cleanup check -assert; stat"
