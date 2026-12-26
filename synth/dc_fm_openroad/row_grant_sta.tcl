define_corners tt ss
foreach c {tt ss} {
    set libs [lsort [glob "$::env(OR_ASAP7_PDK)/lib_unpacked/*_RVT_[string toupper $c]_nldm*.lib"]]
    if {[llength $libs] != 5} {error "Unexpected Liberty set"}
    foreach lib $libs {read_liberty -corner $c $lib}
}
read_verilog $::env(OR_NETLIST)
link_design groq_lpu_chip_top
read_sdc map.sdc
proc row_path {c cell pin file} {
    set src [get_cells $cell]
    set dst [get_pins $pin]
    if {[llength $src] != 1 || [llength $dst] != 1} {error "Expected one source and one capture pin"}
    report_checks -corner $c -path_group core -path_delay max -from $src -to $dst \
        -fields {slew capacitance input_pin net} -digits 4 -no_line_splits > $file
}
proc fifo_paths {c cell stem} {
    set src [get_cells $cell]
    if {[llength $src] != 1} {error "Expected one FIFO launch register"}
    report_checks -corner $c -path_group core -path_delay max -from $src \
        -fields {slew capacitance input_pin net} -digits 4 -no_line_splits > ${stem}.rpt
    report_checks -corner $c -path_group core -path_delay max -from $src \
        -group_count 131072 -endpoint_count 1 -format summary -digits 4 -no_line_splits > ${stem}_endpoints.rpt
}
source targets.tcl
puts "ROW_GRANT_STA_DONE"
exit
