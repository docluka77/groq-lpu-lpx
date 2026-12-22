# DC class.db single-chain experiment. Run in a fresh per-block directory.
set_host_options -max_cores 2
set search_path [concat [list . "$::env(REPO)/rtl" "$::env(GROQ_SYN_ROOT)/libraries/syn"] $search_path]
set target_library [list class.db]
set link_library [list * class.db gtech.db]
set top $::env(SCAN_TOP)
set_svf scan.svf
define_design_lib WORK -path ./work
analyze -format sverilog -define SYNTHESIS $::env(SCAN_FILES)
elaborate $top
current_design $top
link
create_clock -name clk -period 30 [get_ports clk]
set_scan_configuration -style multiplexed_flip_flop -chain_count 1
set_dft_signal -view existing_dft -type ScanClock -port clk -timing {45 55}
if {$top eq "groq_rst_sync"} {
    set_dft_signal -view existing_dft -type Reset -port raw_rst_n_i -active_state 0
    set_dft_signal -view existing_dft -type TestMode -port scan_mode_i -active_state 1
    set_dft_signal -view existing_dft -type Constant -port soft_rst_i -active_state 0
} else {
    set_dft_signal -view existing_dft -type Reset -port rst_n -active_state 0
}
compile -scan -map_effort medium -area_effort none
create_test_protocol
dft_drc -verbose > before.rpt
preview_dft > preview.rpt
insert_dft
dft_drc -verbose > after.rpt
report_scan_path -view existing_dft -chain all > chains.rpt
report_scan_path -view existing_dft -cell all > cells.rpt
write_test_protocol -output scan.spf
change_names -rules verilog -hierarchy
write -format verilog -hierarchy -output scan.v
exit
