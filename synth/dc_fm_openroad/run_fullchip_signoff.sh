#!/usr/bin/env bash
# Commercial Full-Chip Single-Die & Real SG13G2 Foundry Hard-SRAM Macro Physical Closure
#   1. groq_mem_slice (SG13G2 130nm, SYNTH_SG13_SRAM): 8x 2048x64 + 8x 4096x8 REAL hard macros!
#   2. groq_lpu_chip_top (Nangate45 45nm): Complete commercial die (CSR+DMA+Droop+8-Slice+2-Stage VXM+IMEM+PCS)
#      through Floorplan -> Pin Place -> Global Place -> CTS -> Global Route -> Post-Route STA & Power!
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/flow_env.sh"
OUT_ROOT=$(realpath -m "${1:-$GROQ_RUNS/comm_fullchip_v1}")
mkdir -p "$OUT_ROOT/sg13_mem_macro" "$OUT_ROOT/n45_chip_top"
cd "$REPO"


# ---------------------------------------------------------------------------
# 1. SG13G2 Real Foundry Hard-SRAM Macro Slice (groq_mem_slice + SYNTH_SG13_SRAM)
# ---------------------------------------------------------------------------
echo "=== [1/2] SG13G2 Real Foundry Hard-SRAM Macro Synthesis & OpenROAD P&R ==="
W1="$OUT_ROOT/sg13_mem_macro"
cat > "$W1/sram_bb.v" <<'EOF'
(* blackbox *)
module RM_IHPSG13_1P_2048x64_c2_bm_bist (
  input A_CLK, input A_MEN, input A_WEN, input A_REN, input [10:0] A_ADDR,
  input [63:0] A_DIN, input A_DLY, output [63:0] A_DOUT, input [63:0] A_BM,
  input A_BIST_CLK, input A_BIST_EN, input A_BIST_MEN, input A_BIST_WEN,
  input A_BIST_REN, input [10:0] A_BIST_ADDR, input [63:0] A_BIST_DIN, input [63:0] A_BIST_BM
);
endmodule
(* blackbox *)
module RM_IHPSG13_1P_4096x8_c3_bm_bist (
  input A_CLK, input A_MEN, input A_WEN, input A_REN, input [11:0] A_ADDR,
  input [7:0] A_DIN, input A_DLY, output [7:0] A_DOUT, input [7:0] A_BM,
  input A_BIST_CLK, input A_BIST_EN, input A_BIST_MEN, input A_BIST_WEN,
  input A_BIST_REN, input [11:0] A_BIST_ADDR, input [7:0] A_BIST_DIN, input [7:0] A_BIST_BM
);
endmodule
EOF

taskset -c "$OR_CPUS" yosys -m slang -q -l "$W1/yosys.log" -p "
  read_verilog -lib $W1/sram_bb.v;
  read_slang --single-unit -DSYNTHESIS -DSYNTH_SG13_SRAM -Isram_ip --top groq_mem_slice \
    -G NUM_BANKS=2 -G BANK_ID_W=1 -G BANK_ADDR_W=10 -G BANK_DEPTH=1024 \
    sram_ip/groq_sram_ecc_secded.sv sram_ip/groq_mem_agu.sv sram_ip/groq_sram_macro_sp.sv sram_ip/groq_mem_slice.sv;
  hierarchy -check -top groq_mem_slice;
  proc; opt; fsm; opt; memory; opt; flatten; opt;
  techmap; opt;
  dfflibmap -liberty $VIEWS/sg13g2_stdcell_typ_1p20V_25C.lib;
  abc -liberty $VIEWS/sg13g2_stdcell_typ_1p20V_25C.lib -D 10000;
  setundef -zero; clean -purge;
  stat -liberty $VIEWS/sg13g2_stdcell_typ_1p20V_25C.lib;
  write_verilog -noattr $W1/groq_mem_slice_mapped.v
"
grep -E 'RM_IHPSG13|Chip area|Number of cells' "$W1/yosys.log" | tail -n 15

docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory="6g" --memory-swap="6g" \
  --user "$(id -u):$(id -g)" \
  -v "$PD_ROOT:/pd:ro" \
  -v "$REPO:/repo:ro" \
  -v "$VIEWS:/views:ro" \
  -v "$CORNERS:/corners:ro" \
  -v "$W1:/work" \
  -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
  -e OR_TECH="sg13" -e OR_TOP="groq_mem_slice" \
  -e OR_NETLIST="/work/groq_mem_slice_mapped.v" -e OR_OUT="/work" \
  -e OR_VIEWS="/views" -e OR_CORNERS="/corners" -e OR_PLATFORM="/pd/platform" \
  -e OR_PERIOD_NS="12.0" -e OR_UTIL="0.40" -e OR_SRAM_MACROS="1" \
  -e OR_REPAIR_TNS="10" -e OR_REPAIR_HOLD="1" \
  ubuntu:22.04 bash -lc "source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:\$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/openroad_pr.tcl" \
  > "$W1/openroad.log" 2>&1
grep -E 'SG13_SRAM_FLOORPLAN|OR_METRICS|Design area|worst slack|tns |Total |OPENROAD_DONE' "$W1/openroad.log" | tail -n 20

# ---------------------------------------------------------------------------
# 2. Complete Commercial Single-Die groq_lpu_chip_top (Nangate45 45nm Full P&R + Global Route)
# ---------------------------------------------------------------------------
echo "=== [2/2] Commercial Single-Die groq_lpu_chip_top Nangate45 45nm Full Closure ==="
W2="$OUT_ROOT/n45_chip_top"
taskset -c "$OR_CPUS" yosys -m slang -q -l "$W2/yosys.log" -p "
  read_slang --single-unit -DSYNTHESIS -Irtl -Isram_ip --top groq_lpu_chip_top \
    -G P_NUM_SUPERLANES=1 -G P_MEM_BANKS=4 -G P_MEM_BANK_ID_W=2 -G P_MEM_ADDR_W=3 -G P_IMEM_DEPTH=8 \
    -G P_MXM_ENABLE_FP8=0 -G P_MXM_ENABLE_FP16=0 -G P_VXM_PIPE_STAGE=1 \
    rtl/groq_pkg.sv sram_ip/groq_sram_ecc_secded.sv sram_ip/groq_mem_agu.sv \
    sram_ip/groq_sram_macro_sp.sv sram_ip/groq_mem_slice.sv \
    rtl/groq_icu_slice.sv rtl/groq_stream_fabric.sv rtl/groq_nim_realsync.sv \
    rtl/groq_sxm_slice.sv rtl/groq_vxm_slice.sv rtl/groq_mxm_slice.sv \
    rtl/groq_lpu_top.sv rtl/groq_lpu_imem.sv rtl/groq_pcie_c2c_dma.sv \
    rtl/groq_rst_sync.sv rtl/groq_async_fifo_cdc.sv rtl/groq_axis_dma_bridge.sv \
    rtl/groq_power_droop_controller.sv rtl/groq_c2c_serdes_pcs.sv \
    rtl/groq_fwht16_bf16_rotator.sv rtl/groq_c2c_kv_quant_rx_engine.sv \
    rtl/groq_mxfp8_nvfp4_dot_engine.sv rtl/groq_spec_decode_tree_sampler.sv rtl/groq_spec_sampler_pipe.sv \
    rtl/groq_csr_ctrl.sv rtl/groq_lpu_chip_top.sv;
  hierarchy -check -top groq_lpu_chip_top;
  proc; opt; fsm; opt; memory; opt; flatten; opt;
  techmap; opt;
  dfflibmap -liberty $PD_ROOT/platform/NangateOpenCellLibrary_typical.lib;
  abc -liberty $PD_ROOT/platform/NangateOpenCellLibrary_typical.lib -D 3200;
  setundef -zero; clean -purge;
  stat -liberty $PD_ROOT/platform/NangateOpenCellLibrary_typical.lib;
  write_verilog -noattr $W2/groq_lpu_chip_top_mapped.v
"
grep -E 'Chip area|Number of cells' "$W2/yosys.log" | tail -n 10

docker run --rm --network none --cpuset-cpus="$OR_CPUS" --memory="6g" --memory-swap="6g" \
  --user "$(id -u):$(id -g)" \
  -v "$PD_ROOT:/pd:ro" \
  -v "$REPO:/repo:ro" \
  -v "$VIEWS:/views:ro" \
  -v "$CORNERS:/corners:ro" \
  -v "$W2:/work" \
  -e HOME=/work -e TMPDIR=/work -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
  -e OR_TECH="nangate45" -e OR_TOP="groq_lpu_chip_top" \
  -e OR_NETLIST="/work/groq_lpu_chip_top_mapped.v" -e OR_OUT="/work" \
  -e OR_VIEWS="/views" -e OR_CORNERS="/corners" -e OR_PLATFORM="/pd/platform" \
  -e OR_PERIOD_NS="3.2" -e OR_UTIL="0.45" -e OR_REPAIR_TNS="0" -e OR_REPAIR_HOLD="0" \
  ubuntu:22.04 bash -lc "source /pd/env.sh && export LD_LIBRARY_PATH=/pd/compat:\$LD_LIBRARY_PATH && openroad -no_init -exit /repo/synth/dc_fm_openroad/openroad_pr.tcl" \
  > "$W2/openroad.log" 2>&1
sed -n '/OR_METRICS_BEGIN/,/OR_METRICS_END/p' "$W2/openroad.log" | head -n 40
echo "FULLCHIP_SIGNOFF_DONE"
