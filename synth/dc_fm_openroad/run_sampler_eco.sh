#!/usr/bin/env bash
# Deterministic standalone sampler case for OpenROAD v2.0-17598-ga008522d8.
# Never apply numeric cell names to a different design or optimization result.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
flow="$REPO/synth/dc_fm_openroad"
base=$(realpath "${1:?supply sampler_pipe global-route directory}")
out=$(realpath -m "${2:?supply new ECO output directory}")
mkdir -p "$(dirname "$out")"
mkdir "$out"
start=$base
test -r "$base/global.odb"
test -r "$base/global.sdc"
for phase in setup1 setup2 skew pre_tie_replay ties tied fanout replay; do
  work="$out/$phase"
  mkdir "$work"
  echo "Running sampler $phase"
  if [[ $phase == skew ]]; then
    # The insertion point is uniquely associated with this physical netlist.
    (cd "$base" && echo '82113ec2bb7575e688ff067135f6a88cc1fcea5264bed2f9af1a0025a8b13957  routed_netlist.v' | sha256sum -c -)
  fi
  if [[ $phase == ties ]]; then
    (cd "$base" && echo '9cd0a1a2d0733c50a894f0c76f5cab5c00dc351bc5f6710967c6f818ee886ace  routed_netlist.v' | sha256sum -c -)
  fi
  if [[ $phase == fanout ]]; then
    (cd "$base" && echo '05da3bb0025eaddde020e436fe81f3f8c627a3c979c5cf3322aae854ad2ba59a  routed_netlist.v' | sha256sum -c -)
  fi
  sha256sum "$base"/global.{odb,sdc} > "$work/inputs.sha256"
  docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory=5g --memory-swap=5g \
    --user "$(id -u):$(id -g)" -v "$PD_ROOT:/pd:ro" -v "$ASAP7_PDK:/asap7:ro" \
    -v "$base:/base:ro" -v "$REPO:/repo:ro" -v "$work:/work" -w /work \
    -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 -e PHASE="$phase" \
    ubuntu:22.04 bash -c 'source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:$LD_LIBRARY_PATH && exec openroad -threads 1 -no_init -exit /repo/synth/dc_fm_openroad/sampler_eco.tcl' \
    > "$work/openroad.log" 2>&1
  grep -qx ECO_DONE "$work/openroad.log"
  # OpenSTA includes a timestamp in the header.
  cmp <(tail -n+5 "$start/global.sdc") <(tail -n+5 "$work/global.sdc")
  base=$work
done
python3 -B "$flow/check_sampler_eco.py" --check-limits "$out/fanout" "$out/replay" | tee "$out/metrics.json"
bash "$flow/run_sampler_eco_fm.sh" "$start/groq_spec_sampler_pipe_mapped.v" "$out/replay/routed_netlist.v" "$out/fm"
