# Shared VCS check for a composed routed slot or fully placed IMEM parent.
cells="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
models=("${cells}"_{AO,INVBUF,OA,SIMPLE}_RVT_TT_201020.v "${cells}_SEQ_RVT_TT_220101.v" "$ASAP7_PDK/verilog/fakeram7_2048x39.v")
bench="$REPO/uvm_tb/vcs/native_sram/tb_gate_imem.sv"
sha256sum routed_netlist.v "$bench" "${models[@]}" composed.v >>inputs.sha256
opts=()
case "${OR_IMEM_DELAY:-default}" in
    default) ;;
    unit) opts+=(+delay_mode_unit) ;;
    *) echo "Choose default or unit delay" >&2; exit 2 ;;
esac
printf '%s\n' "${OR_IMEM_DELAY:-default}" >simulation_mode.txt
if [[ ${OR_IMEM_PREFETCH:-0} == 1 ]]; then opts+=(+define+NATIVE_ISSUE_PIPE); fi
vcs "${opts[@]}" -full64 -sverilog -timescale=1ns/1ps -top tb_gate_imem -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" +define+SYNTH_ASAP7_SRAM "${models[@]}" composed.v "$bench" >compile.log 2>&1
./simv >sim.log 2>&1
grep -F 'IMEM_GATE_PASS rows=32768 slots=262144 delays=15 stalls=128' sim.log
rc=0;./simv +FLIP_WRITE >negative.log 2>&1 || rc=$?
test $rc -le 1
test "$(grep -c '^Fatal:' negative.log)" = 1
grep -F 'IMEM mismatch row=0 slot=0' negative.log
if grep -F 'IMEM_GATE_PASS' negative.log;then exit 3;fi
sha256sum --quiet -c inputs.sha256
