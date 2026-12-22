# Shared by the bash entry points. An explicit site setup may supply tools/PDKs.
if [[ -n ${GROQ_ENV_SH:-} ]]; then
  source "$GROQ_ENV_SH"
fi
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
GROQ_RUNS=$(realpath -m "${GROQ_RUNS:-$HOME/groq_runs}")
PD_ROOT=${PD_ROOT:-$GROQ_RUNS/scale64/pd}
VIEWS=${VIEWS:-$GROQ_RUNS/kv_sg13/public_views}
CORNERS=${CORNERS:-$GROQ_RUNS/kv_sg13_close/views}
ASAP7_PDK=${ASAP7_PDK:-$GROQ_RUNS/asap7_pdk}
# fm_shell replaces SYNOPSYS with its own installation root on startup.
if [[ -z ${GROQ_SYN_ROOT:-} && -r ${SYNOPSYS:-}/libraries/syn/class.db ]]; then
  export GROQ_SYN_ROOT="$SYNOPSYS"
fi
# Respect cpusets (including non-contiguous allocations) on both WSL and servers.
if [[ -z ${OR_CPUS:-} ]]; then
  OR_CPUS=$(python3 -c 'import os; print(",".join(map(str, sorted(os.sched_getaffinity(0))[:2])))')
fi
taskset -c "$OR_CPUS" true
