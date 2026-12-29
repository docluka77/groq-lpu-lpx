# OpenROAD 2.0 physical implementation (P&R + CTS + Global Route + Post-Route STA & Power)
# Supports both IHP SG13G2 (130nm, TT/SS/FF multi-corner) and Nangate45 (45nm, TT).
# Environment: OR_TECH (sg13 | nangate45), OR_TOP, OR_NETLIST, OR_OUT, OR_PERIOD_NS, OR_UTIL
if {[info exists ::env(OR_THREADS)]} {
    set_thread_count $::env(OR_THREADS)
} else {
    set_thread_count 2
}
set tech $::env(OR_TECH)
set top $::env(OR_TOP)
set work $::env(OR_OUT)
set period $::env(OR_PERIOD_NS)
set util 0.45
if {[info exists ::env(OR_UTIL)]} { set util $::env(OR_UTIL) }

if {$tech eq "sg13"} {
    set views $::env(OR_VIEWS)
    set corners $::env(OR_CORNERS)
    read_lef $views/sg13g2_tech.lef
    read_lef $views/sg13g2_stdcell.lef
    read_liberty $views/sg13g2_stdcell_typ_1p20V_25C.lib
    if {[info exists ::env(OR_SRAM_MACROS)] && $::env(OR_SRAM_MACROS) eq "1"} {
        read_lef $views/RM_IHPSG13_1P_2048x64_c2_bm_bist.lef
        read_lef $views/RM_IHPSG13_1P_4096x8_c3_bm_bist.lef
        read_liberty $views/RM_IHPSG13_1P_2048x64_c2_bm_bist_typ_1p20V_25C.lib
        read_liberty $views/RM_IHPSG13_1P_4096x8_c3_bm_bist_typ_1p20V_25C.lib
    }
    read_verilog $::env(OR_NETLIST)
    link_design $top

    # Compute die area and place real SG13G2 SRAM hard macros deterministically when enabled
    set block [ord::get_db_block]
    set dbu [$block getDbUnitsPerMicron]
    set cell_area 0.0
    set sram_macros {}
    foreach inst [$block getInsts] {
        set m [$inst getMaster]
        set w_um [expr {double([$m getWidth])/$dbu}]
        set h_um [expr {double([$m getHeight])/$dbu}]
        set cell_area [expr {$cell_area + $w_um * $h_um}]
        if {[string match RM_IHPSG13_1P_* [$m getName]]} {
            lappend sram_macros [list [$inst getName] $w_um $h_um]
        }
    }
    set has_sram [expr {[info exists ::env(OR_SRAM_MACROS)] && $::env(OR_SRAM_MACROS) eq "1" && [llength $sram_macros] > 0}]
    if {$has_sram} {
        # Sort macros into 2 facing rows (R180 bottom, R0 top) around a central 400um logic channel
        set sorted_macros [lsort -dictionary -index 0 $sram_macros]
        set n_mac [llength $sorted_macros]
        set per_row [expr {($n_mac + 1) / 2}]
        set macro_gap 60.0
        set pair_gap 480.0
        set margin 100.0
        set row0_w 0.0
        set row1_w 0.0
        set max_h 0.0
        for {set i 0} {$i < $n_mac} {incr i} {
            lassign [lindex $sorted_macros $i] mname mw mh
            set max_h [expr {max($max_h, $mh)}]
            if {$i < $per_row} {
                set row0_w [expr {$row0_w + $mw + $macro_gap}]
            } else {
                set row1_w [expr {$row1_w + $mw + $macro_gap}]
            }
        }
        set die_w [expr {ceil((2.0*$margin + max($row0_w, $row1_w)) / 10.0) * 10.0}]
        set die_h [expr {ceil((2.0*$margin + 2.0*$max_h + $pair_gap) / 10.0) * 10.0}]
        set side $die_w
        initialize_floorplan -site CoreSite -die_area [list 0 0 $die_w $die_h] \
            -core_area [list 20 20 [expr {$die_w-20}] [expr {$die_h-20}]]
        source $views/make_tracks.tcl
        source $views/setRC.tcl
        set x0 $margin
        set x1 $margin
        for {set i 0} {$i < $n_mac} {incr i} {
            lassign [lindex $sorted_macros $i] mname mw mh
            if {$i < $per_row} {
                place_macro -macro_name $mname -location [list $x0 $margin] -orientation R180
                set x0 [expr {$x0 + $mw + $macro_gap}]
            } else {
                place_macro -macro_name $mname -location [list $x1 [expr {$margin + $max_h + $pair_gap}]] -orientation R0
                set x1 [expr {$x1 + $mw + $macro_gap}]
            }
        }
        set gp_dens 0.42
        puts "SG13_SRAM_FLOORPLAN macros=$n_mac die_w=$die_w die_h=$die_h"
    } else {
        set num_pins [llength [$block getBTerms]]
        set side_area [expr {ceil(sqrt($cell_area / $util) / 10.0) * 10.0 + 40.0}]
        set side_pins [expr {ceil(($num_pins * 1.25 / 4.0) / 10.0) * 10.0 + 40.0}]
        set side [expr {max(80.0, max($side_area, $side_pins))}]
        set core_area_um2 [expr {($side - 30.0) * ($side - 30.0)}]
        set gp_dens [expr {min(0.65, max(0.25, $cell_area / $core_area_um2 + 0.12))}]
        initialize_floorplan -site CoreSite -die_area [list 0 0 $side $side] \
            -core_area [list 15 15 [expr {$side-15}] [expr {$side-15}]]
        source $views/make_tracks.tcl
        source $views/setRC.tcl
    }
    add_global_connection -net VDD -pin_pattern {^(VDD!?|VDDARRAY!)$} -power
    add_global_connection -net VSS -pin_pattern {^VSS!?$} -ground
    global_connect

    create_clock -name core -period $period [get_ports clk]
    set inputs {}
    foreach p [all_inputs] {
        set n [get_full_name $p]
        if {$n ne "clk" && $n ne "rst_n"} { lappend inputs $p }
    }
    set_input_delay -clock core [expr {$period * 0.10}] $inputs
    set_driving_cell -lib_cell sg13g2_buf_2 $inputs
    set_output_delay -clock core [expr {$period * 0.10}] [all_outputs]
    set_load 0.01 [all_outputs]
    if {[llength [get_ports -quiet rst_n]] > 0} {
        set_false_path -from [get_ports rst_n]
        set_case_analysis 1 [get_ports rst_n]
    }
    if {[llength [get_ports -quiet scan_mode_i]] > 0} {
        set_case_analysis 0 [get_ports scan_mode_i]
    }
    repair_tie_fanout sg13g2_tiehi/L_HI
    repair_tie_fanout sg13g2_tielo/L_LO
    if {$has_sram} {
        set_routing_layers -signal Metal2-TopMetal1 -clock Metal3-TopMetal1
        set_global_routing_layer_adjustment Metal2-Metal5 0.05
    } else {
        set_routing_layers -signal Metal2-Metal5 -clock Metal3-Metal5
        set_global_routing_layer_adjustment Metal2-Metal5 0.05
    }
    place_pins -hor_layers Metal3 -ver_layers Metal2
    global_placement -density $gp_dens -timing_driven
    estimate_parasitics -placement
    repair_design -slew_margin 10 -cap_margin 10 -max_wire_length 230
    detailed_placement
    if {$has_sram} {
        clock_tree_synthesis -buf_list {sg13g2_buf_4 sg13g2_buf_8 sg13g2_buf_16} -root_buf sg13g2_buf_16 -obstruction_aware
    } else {
        clock_tree_synthesis -buf_list {sg13g2_buf_4 sg13g2_buf_8 sg13g2_buf_16} -root_buf sg13g2_buf_16
    }
    detailed_placement
    set_propagated_clock [all_clocks]
    estimate_parasitics -placement
    if {[llength [$block getInsts]] > 100000} {
        puts "=== OR_POST_CTS_CHECKPOINT top=$top tech=$tech die_side_um=$side period_ns=$period ==="
        report_design_area
        report_worst_slack -max -digits 4
        report_worst_slack -min -digits 4
        report_tns -digits 4
        write_db $work/post_cts.odb
    }
    set repair_tns 25
    if {[info exists ::env(OR_REPAIR_TNS)]} { set repair_tns $::env(OR_REPAIR_TNS) }
    if {$repair_tns > 0} {
        repair_timing -setup -max_passes 2 -repair_tns $repair_tns
    }
    set repair_hold 1
    if {[info exists ::env(OR_REPAIR_HOLD)]} { set repair_hold $::env(OR_REPAIR_HOLD) }
    if {$repair_hold > 0} {
        repair_timing -hold -hold_margin 0.03 -max_buffer_percent 10
    }
    detailed_placement
    check_placement
    if {$has_sram} {
        global_route -guide_file $work/route.guide -congestion_iterations 15 -allow_congestion -verbose
    } else {
        global_route -guide_file $work/route.guide -congestion_iterations 40 -allow_congestion
    }
    estimate_parasitics -global_routing
} elseif {$tech eq "nangate45"} {
    set platform $::env(OR_PLATFORM)
    read_lef $platform/NangateOpenCellLibrary.tech.lef
    read_lef $platform/NangateOpenCellLibrary.macro.mod.lef
    read_liberty $platform/NangateOpenCellLibrary_typical.lib
    read_verilog $::env(OR_NETLIST)
    link_design $top

    set block [ord::get_db_block]
    set dbu [$block getDbUnitsPerMicron]
    set cell_area 0.0
    foreach inst [$block getInsts] {
        set m [$inst getMaster]
        set cell_area [expr {$cell_area + (double([$m getWidth])/$dbu)*(double([$m getHeight])/$dbu)}]
    }
    set num_pins [llength [$block getBTerms]]
    set side_area [expr {ceil(sqrt($cell_area / $util) / 5.0) * 5.0 + 20.0}]
    set side_pins [expr {ceil(($num_pins * 0.45 / 4.0) / 5.0) * 5.0 + 20.0}]
    set side [expr {max(40.0, max($side_area, $side_pins))}]
    set core_area_um2 [expr {($side - 16.0) * ($side - 16.0)}]
    set gp_dens [expr {min(0.65, max(0.25, $cell_area / $core_area_um2 + 0.12))}]
    initialize_floorplan -site FreePDK45_38x28_10R_NP_162NW_34O \
        -die_area [list 0 0 $side $side] -core_area [list 8 8 [expr {$side-8}] [expr {$side-8}]]
    source $platform/make_tracks.tcl
    source $platform/setRC.tcl
    add_global_connection -net VDD -inst_pattern .* -pin_pattern {^VDD$} -power
    add_global_connection -net VSS -inst_pattern .* -pin_pattern {^VSS$} -ground
    global_connect

    set clk_port_obj [get_ports -quiet clk]
    if {[llength $clk_port_obj] == 0} { set clk_port_obj [get_ports -quiet core_clk] }
    create_clock -name core -period $period $clk_port_obj
    set has_host_clk [expr {[llength [get_ports -quiet s_axis_aclk]] > 0}]
    if {$has_host_clk} {
        create_clock -name host_clk -period [expr {$period * 2.0}] [get_ports s_axis_aclk]
        set_clock_groups -asynchronous -group {core} -group {host_clk}
    }
    set inputs {}
    foreach p [all_inputs] {
        set n [get_full_name $p]
        if {$n ne "clk" && $n ne "core_clk" && $n ne "s_axis_aclk" && $n ne "rst_n" && $n ne "core_rst_n" && $n ne "s_axis_aresetn"} {
            lappend inputs $p
        }
    }
    set_input_delay -clock core [expr {$period * 0.10}] $inputs
    set_driving_cell -lib_cell BUF_X1 $inputs
    set_output_delay -clock core [expr {$period * 0.10}] [all_outputs]
    set_load 5 [all_outputs]
    foreach rname {rst_n core_rst_n s_axis_aresetn raw_rst_n_i} {
        if {[llength [get_ports -quiet $rname]] > 0} {
            set_false_path -from [get_ports $rname]
            set_case_analysis 1 [get_ports $rname]
        }
    }
    if {[llength [get_ports -quiet scan_mode_i]] > 0} {
        set_case_analysis 0 [get_ports scan_mode_i]
    }
    repair_tie_fanout -separation 1 LOGIC0_X1/Z
    repair_tie_fanout -separation 1 LOGIC1_X1/Z
    set_routing_layers -signal metal2-metal8 -clock metal3-metal8
    place_pins -hor_layers metal3 -ver_layers metal4
    global_placement -density $gp_dens -timing_driven
    estimate_parasitics -placement
    repair_design
    detailed_placement
    clock_tree_synthesis -root_buf BUF_X4 -buf_list {BUF_X4 BUF_X8}
    detailed_placement
    set_propagated_clock [all_clocks]
    estimate_parasitics -placement
    if {[llength [$block getInsts]] > 100000} {
        puts "=== OR_POST_CTS_CHECKPOINT top=$top tech=$tech die_side_um=$side period_ns=$period ==="
        report_design_area
        report_worst_slack -max -digits 4
        report_worst_slack -min -digits 4
        report_tns -digits 4
        write_db $work/post_cts.odb
    }
    set repair_tns 25
    if {[info exists ::env(OR_REPAIR_TNS)]} { set repair_tns $::env(OR_REPAIR_TNS) }
    if {$repair_tns > 0} {
        repair_timing -setup -max_passes 2 -repair_tns $repair_tns
    }
    set repair_hold 1
    if {[info exists ::env(OR_REPAIR_HOLD)]} { set repair_hold $::env(OR_REPAIR_HOLD) }
    if {$repair_hold > 0} {
        repair_timing -hold -hold_margin 0.01 -max_buffer_percent 10
        detailed_placement
        check_placement
    }
    set grt_iters 40
    if {[llength [$block getInsts]] > 100000} { set grt_iters 15 }
    global_route -guide_file $work/route.guide -congestion_iterations $grt_iters -allow_congestion -verbose
    estimate_parasitics -global_routing
} elseif {$tech eq "asap7"} {
    # Official OpenROAD ASAP7 7nm FinFET PDK (RVT 7.5-track, TT 0.70V 25C + SS 0.63V 100C)
    # NOTE: ASAP7 Liberty time_unit = 1ps, capacitive_load_unit = 1fF!
    set pdk $::env(OR_ASAP7_PDK)
    set period_ps [expr {$period * 1000.0}]
    define_corners tt ss
    read_lef $pdk/lef/asap7_tech_1x_201209.lef
    read_lef $pdk/lef/asap7sc7p5t_28_R_1x_220121a.lef
    foreach libf {
        asap7sc7p5t_AO_RVT_TT_nldm_211120.lib
        asap7sc7p5t_INVBUF_RVT_TT_nldm_220122.lib
        asap7sc7p5t_OA_RVT_TT_nldm_211120.lib
        asap7sc7p5t_SEQ_RVT_TT_nldm_220123.lib
        asap7sc7p5t_SIMPLE_RVT_TT_nldm_211120.lib
    } {
        read_liberty -corner tt $pdk/lib_unpacked/$libf
    }
    foreach libf {
        asap7sc7p5t_AO_RVT_SS_nldm_211120.lib
        asap7sc7p5t_INVBUF_RVT_SS_nldm_220122.lib
        asap7sc7p5t_OA_RVT_SS_nldm_211120.lib
        asap7sc7p5t_SEQ_RVT_SS_nldm_220123.lib
        asap7sc7p5t_SIMPLE_RVT_SS_nldm_211120.lib
    } {
        read_liberty -corner ss $pdk/lib_unpacked/$libf
    }
    if {[info exists ::env(OR_SRAM_MACROS)] && $::env(OR_SRAM_MACROS) eq "1"} {
        read_lef $pdk/lef/fakeram7_2048x39.lef
        read_liberty -corner tt $pdk/lib_unpacked/fakeram7_2048x39.lib
        if {[file exists $pdk/lib_unpacked/fakeram7_2048x39_ss.lib]} {
            read_liberty -corner ss $pdk/lib_unpacked/fakeram7_2048x39_ss.lib
        } else {
            read_liberty -corner ss $pdk/lib_unpacked/fakeram7_2048x39.lib
        }
    }
    set local_ecc 0
    if {[info exists ::env(OR_LOCAL_ECC)] && $top in {groq_native_lmem groq_native_lmem7w groq_native_kv}} {
        set local_ecc [expr {$::env(OR_LOCAL_ECC) in {tree specialized replicas}}]
    }
    set imem_parent [expr {$top eq "groq_native_imem" &&
        [info exists ::env(OR_IMEM_PARENT)] && $::env(OR_IMEM_PARENT) eq "1"}]
    if {$imem_parent} {
        read_lef $work/slot.lef
        foreach c {tt ss} {read_liberty -corner $c $work/slot_$c.lib}
    }
    read_verilog $::env(OR_NETLIST)
    link_design $top

    # Audit the ECC input feedthrough before sizing can change the load count.
    if {$top eq "groq_native_kv"} {
        set block [ord::get_db_block]
        set data_nets {}
        set loads 0
        foreach port [$block getBTerms] {
            if {![regexp {^data_i\\?\[([0-9]+)\\?\]$} [$port getName] _ index]} {continue}
            set net [$port getNet]
            if {$net eq "NULL" || ![llength [$net getITerms]]} {continue}
            if {$index >= 512 || [$port getIoType] ne "INPUT"} {error "unexpected KV data terminal"}
            lappend data_nets [$net getName]
            incr loads [llength [$net getITerms]]
        }
        set n [llength [lsort -unique $data_nets]]
        puts "KV_DATA_CONNECTED $n loads=$loads"
        if {$n != 512} {error "KV ECC data inputs disconnected or shorted"}
    }

    # The chip is mapped with literal constants. Give each such load
    # a physical driver before computing area, placing cells and timing.
    # Reproduce the saved parameter checkpoint for the separate GRT
    # diagnostic. Only that branch materializes literals after CTS.
    set cfg_paired [expr {$top eq "groq_native_params" &&
        [info exists ::env(OR_CFG_PAIRED)] && $::env(OR_CFG_PAIRED) eq "1"}]
    if {$cfg_paired} {
        source /repo/synth/dc_fm_openroad/native_cfg_placement.tcl
        puts "NATIVE_CFG_PAIRED"
    }
    set native_checkpoint [expr {$top eq "groq_native_params" &&
        [info exists ::env(OR_NATIVE_CHECKPOINT)] && $::env(OR_NATIVE_CHECKPOINT) eq "1"}]
    if {!$native_checkpoint && ($top eq "groq_lpu_chip_top" || [string match groq_native_* $top])} {
        set flow_dir /repo/synth/dc_fm_openroad
        if {[info exists ::env(OR_FLOW_DIR)]} {set flow_dir $::env(OR_FLOW_DIR)}
        source $flow_dir/asap7_literal_ties.tcl
        materialize_asap7_ties 0
    }
    set block [ord::get_db_block]
    set dbu [$block getDbUnitsPerMicron]
    set cell_area 0.0
    set sram_macros {}
    foreach inst [$block getInsts] {
        set m [$inst getMaster]
        set w_um [expr {double([$m getWidth])/$dbu}]
        set h_um [expr {double([$m getHeight])/$dbu}]
        set cell_area [expr {$cell_area + $w_um * $h_um}]
        if {($imem_parent && [$m getName] eq "groq_native_slot") ||
            (!$imem_parent && [string match fakeram7_* [$m getName]])} {
            lappend sram_macros [list [$inst getName] $w_um $h_um]
        }
    }
    set has_sram [expr {[info exists ::env(OR_SRAM_MACROS)] && $::env(OR_SRAM_MACROS) eq "1" && [llength $sram_macros] > 0}]
    if {[string match groq_native_* $top]} {
        if {!$has_sram} {error "Native floorplan requires SRAM macros"}
        set sorted_macros [lsort -dictionary -index 0 $sram_macros]
        set n_mac [llength $sorted_macros]
        set expected [dict get {groq_native_slot 64 groq_native_params 80 groq_native_imem 512 groq_native_kv 64 groq_native_cluster 944 groq_native_kernel 4 groq_native_lmem 16 groq_native_lmem7w 16} $top]
        if {$imem_parent} {set expected 8}
        if {$n_mac != $expected} {error "Expected $expected SRAM macros, got $n_mac"}
        # Group the 4 width slices of a page. Alternate facing rows and
        # reserve routing channels on both sides of each long memory edge.
        set pitch_x 39.96
        set pitch_y 216.00
        set margin 27.00
        set cols [expr {4*int(ceil(sqrt($n_mac*$pitch_y/$pitch_x)/4))}]
        set rows [expr {int(ceil(double($n_mac)/$cols))}]
        if {$cfg_paired} {
            set pitch_x 27.00
            set pitch_y 181.44
            set margin 13.50
            set cols 20
            set rows 4
            set cfg_sites {}
        }
        if {$top eq "groq_native_slot"} {
            set pitch_x 27.00
            set pitch_y 181.44
            set margin 13.50
            set cols 32
            set rows 2
            set slot_sites {}
        }
        set compact [expr {$top eq "groq_native_imem" &&
            [info exists ::env(OR_STABLE_GPL)] && $::env(OR_STABLE_GPL) eq "1"}]
        if {$local_ecc} {
            set pitch_x 27.00
            set pitch_y 181.44
            set margin 13.50
            set cols [expr {$n_mac==16?8:16}]
            set rows [expr {$n_mac/$cols}]
            set ecc_sites {}
        }
        if {$imem_parent} {
            if {$compact} {error "OR_STABLE_GPL targets the 512-macro flat floorplan"}
            set pitch_x 918.00
            set pitch_y 432.00
            set cols 2
            set rows 4
        }
        if {$compact} {
            # 8 independent slots in a 4x2 array. Within a slot, group all
            # sixteen pages of a 39-bit lane in a single 4x4 rectangle.
            set pitch_x 26.46
            set pitch_y 178.20
            set margin 13.50
            set cols 64
            set rows 8
            set sites {}
        }
        set die_w [expr {2*$margin+$cols*$pitch_x}]
        set die_h [expr {2*$margin+$rows*$pitch_y}]
        set side $die_w
        initialize_floorplan -site asap7sc7p5t -die_area [list 0 0 $die_w $die_h] \
            -core_area [list 5.4 5.4 [expr {$die_w-5.4}] [expr {$die_h-5.4}]]
        source $pdk/openRoad/make_tracks.tcl
        source $pdk/setRC.tcl
        for {set i 0} {$i<$n_mac} {incr i} {
            lassign [lindex $sorted_macros $i] name w h
            if {$w>=$pitch_x || $h>=$pitch_y} {error "bad pitch for $name"}
            set col [expr {$i % $cols}]
            set row [expr {$i / $cols}]
            if {$top eq "groq_native_slot"} {
                set key [string map [list "\\" ""] $name]
                if {![regexp {^hard\.depth\[([0-9]+)\]\.width\[([0-3])\]\.ram$} $key _ page lane] ||
                    $page>=16} {error "IMEM slot hierarchy mismatch: $name"}
                set col [expr {$lane*8+($page%8)}]
                set row [expr {$page/8}]
                if {[dict exists $slot_sites $col,$row]} {error "duplicate IMEM slot location"}
                dict set slot_sites $col,$row $key
                set x [expr {$margin+$col*$pitch_x+3.24}]
                set y [expr {$margin+$row*$pitch_y+7.29}]
            } elseif {$cfg_paired} {
                lassign [native_cfg_site $name] col row
                if {[dict exists $cfg_sites $col,$row]} {error "duplicate CFG site"}
                dict set cfg_sites $col,$row $name
                set x [expr {$margin+$col*$pitch_x+3.24}]
                set y [expr {$margin+$row*$pitch_y+7.29}]
            } elseif {$local_ecc} {
                set key [string map [list "\\" ""] $name]
                if {![regexp {gen_banks\[([0-3])\]\.gen_sub_macro\[([0-1])\]\.u_sram_macro[./]gen_asap7_word\.u_asap7_ram_(hi|lo)$} $key _ bank half word]} {error "bad macro $name"}
                set stripe 0
                if {$n_mac==64 && ![regexp {stripe\[([0-3])\]} $key _ stripe]} {error "missing stripe"}
                set col [expr {8*($stripe%2)+4*$half+2*($word eq "hi")+($bank%2)}]
                set row [expr {2*($stripe/2)+($bank/2)}]
                if {[dict exists $ecc_sites $col,$row]} {error "duplicate ECC site"}
                dict set ecc_sites $col,$row $name
                set x [expr {$margin+$col*$pitch_x+3.24}]
                set y [expr {$margin+$row*$pitch_y+7.29}]
            } elseif {$compact} {
                set key [string map [list "\\" ""] $name]
                if {![regexp {^banks\[([0-7])\]\.bank[./]hard\.depth\[([0-9]+)\]\.width\[([0-3])\]\.ram$} $key _ bank page lane] ||
                    $page>=16} {error "IMEM hierarchy mismatch: $name"}
                set col [expr {($bank%4)*16+4*$lane+$page%4}]
                set row [expr {($bank/4)*4+$page/4}]
                if {[dict exists $sites $col,$row]} {error "duplicate IMEM location"}
                dict set sites $col,$row $key
                set x [expr {$margin+$col*$pitch_x+3.078}]
                set y [expr {$margin+$row*$pitch_y+5.67}]
            } else {
                set x [expr {$margin+$col*$pitch_x+9.72}]
                set y [expr {$margin+$row*$pitch_y+24.57}]
            }
            set orient [expr {$row%2 ? "MX" : "R0"}]
            place_macro -macro_name $name -location [list $x $y] -orientation $orient
        }
        # Avoid a million-bin grid on sparse macro blocks. The standard
        # cells still need room for the hold buffers on the host pins.
        set gp_dens [expr {$top eq "groq_native_cluster" ? 0.40 : 0.06}]
        if {$local_ecc} {
            set gp_dens [expr {$top eq "groq_native_kv" ? 0.10 : 0.14}]
        }
        puts "ASAP7_SRAM_FLOORPLAN macros=$n_mac die_w=$die_w die_h=$die_h"
        write_db $work/macro_floorplan.odb
    } elseif {$has_sram} {
        set sorted_macros [lsort -dictionary -index 0 $sram_macros]
        set n_mac [llength $sorted_macros]
        set per_row [expr {($n_mac + 1) / 2}]
        set macro_gap 18.36
        set pair_gap 70.20
        set margin 20.25
        set row0_w 0.0
        set row1_w 0.0
        set max_h 0.0
        for {set i 0} {$i < $n_mac} {incr i} {
            lassign [lindex $sorted_macros $i] mname mw mh
            set mw_snap [expr {ceil($mw / 0.27) * 0.27}]
            set mh_snap [expr {ceil($mh / 0.27) * 0.27}]
            set max_h [expr {max($max_h, $mh_snap)}]
            if {$i < $per_row} {
                set row0_w [expr {$row0_w + $mw_snap + $macro_gap}]
            } else {
                set row1_w [expr {$row1_w + $mw_snap + $macro_gap}]
            }
        }
        set die_w [expr {ceil((2.0*$margin + max($row0_w, $row1_w)) / 5.4) * 5.4}]
        set die_h [expr {ceil((2.0*$margin + 2.0*$max_h + $pair_gap) / 5.4) * 5.4}]
        set side $die_w
        initialize_floorplan -site asap7sc7p5t -die_area [list 0 0 $die_w $die_h] \
            -core_area [list 5.4 5.4 [expr {$die_w-5.4}] [expr {$die_h-5.4}]]
        source $pdk/openRoad/make_tracks.tcl
        source $pdk/setRC.tcl
        set x0 $margin
        set x1 $margin
        for {set i 0} {$i < $n_mac} {incr i} {
            lassign [lindex $sorted_macros $i] mname mw mh
            set mw_snap [expr {ceil($mw / 0.27) * 0.27}]
            if {$i < $per_row} {
                place_macro -macro_name $mname -location [list $x0 $margin] -orientation R0
                set x0 [expr {$x0 + $mw_snap + $macro_gap}]
            } else {
                place_macro -macro_name $mname -location [list $x1 [expr {$margin + $max_h + $pair_gap}]] -orientation MX
                set x1 [expr {$x1 + $mw_snap + $macro_gap}]
            }
        }
        set gp_dens 0.45
        puts "ASAP7_SRAM_FLOORPLAN macros=$n_mac die_w=$die_w die_h=$die_h"
    } else {
        set num_pins [llength [$block getBTerms]]
        # Snap die_area to exact 0.27um (row height) and 0.054um (site width) multiples
        set side_area [expr {ceil(sqrt($cell_area / $util) / 2.7) * 2.7 + 8.1}]
        set side_pins [expr {ceil(($num_pins * 0.144 / 4.0) / 2.7) * 2.7 + 8.1}]
        set side [expr {max(16.2, max($side_area, $side_pins))}]
        set core_area_um2 [expr {($side - 5.4) * ($side - 5.4)}]
        set gp_dens [expr {min(0.65, max(0.30, $cell_area / $core_area_um2 + 0.12))}]
        initialize_floorplan -site asap7sc7p5t \
            -die_area [list 0 0 $side $side] -core_area [list 2.7 2.7 [expr {$side-2.7}] [expr {$side-2.7}]]
        source $pdk/openRoad/make_tracks.tcl
        source $pdk/setRC.tcl
    }
    add_global_connection -net VDD -inst_pattern .* -pin_pattern {^VDD$} -power
    add_global_connection -net VSS -inst_pattern .* -pin_pattern {^VSS$} -ground
    global_connect

    set_dont_use {*x1p*_ASAP7* *xp*_ASAP7* SDF* ICG*}

    set clk_port_obj [get_ports -quiet clk]
    if {[llength $clk_port_obj] == 0} { set clk_port_obj [get_ports -quiet core_clk] }
    create_clock -name core -period $period_ps $clk_port_obj
    set has_host_clk [expr {[llength [get_ports -quiet s_axis_aclk]] > 0}]
    if {$has_host_clk} {
        create_clock -name host_clk -period [expr {$period_ps * 2.0}] [get_ports s_axis_aclk]
        set_clock_groups -asynchronous -group {core} -group {host_clk}
    }
    # The AXIS interface belongs to the host domain. Assigning its IO
    # delay to core would cut these checks under the asynchronous groups.
    set inputs {}
    set outputs {}
    set host_inputs {}
    set host_outputs {}
    foreach p [all_inputs] {
        set n [get_full_name $p]
        if {$n in {clk core_clk s_axis_aclk rst_n core_rst_n s_axis_aresetn}} {continue}
        if {$has_host_clk && [string match s_axis_t* $n]} {
            lappend host_inputs $p
        } else {
            lappend inputs $p
        }
    }
    foreach p [all_outputs] {
        if {$has_host_clk && [string match s_axis_t* [get_full_name $p]]} {
            lappend host_outputs $p
        } else {
            lappend outputs $p
        }
    }
    if {[llength $inputs]} {set_input_delay -clock core [expr {$period_ps * 0.10}] $inputs}
    if {[llength $outputs]} {set_output_delay -clock core [expr {$period_ps * 0.10}] $outputs}
    if {[llength $host_inputs]} {set_input_delay -clock host_clk [expr {$period_ps * 0.20}] $host_inputs}
    if {[llength $host_outputs]} {set_output_delay -clock host_clk [expr {$period_ps * 0.20}] $host_outputs}
    set_driving_cell -lib_cell BUFx2_ASAP7_75t_R [concat $inputs $host_inputs]
    puts "ASAP7_IO core_in=[llength $inputs] core_out=[llength $outputs] host_in=[llength $host_inputs] host_out=[llength $host_outputs]"
    if {$top eq "groq_lpu_chip_top" && $has_host_clk && ([llength $host_inputs] != 148 || [llength $host_outputs] != 1)} {
        error "Unexpected AXIS port count"
    }
    set_load 5.0 [all_outputs]
    foreach rname {rst_n core_rst_n s_axis_aresetn raw_rst_n_i} {
        if {[llength [get_ports -quiet $rname]] > 0} {
            set_false_path -from [get_ports $rname]
            set_case_analysis 1 [get_ports $rname]
        }
    }
    if {[llength [get_ports -quiet scan_mode_i]] > 0} {
        set_false_path -from [get_ports scan_mode_i]
        set_case_analysis 0 [get_ports scan_mode_i]
    }
    if {$top eq "groq_lpu_chip_top" && [info exists ::env(OR_CHIP_MAP_STA)] && $::env(OR_CHIP_MAP_STA) eq "1"} {
        # Same libraries, clocks and port constraints as the physical flow.
        # No placement, parasitics, CTS, resizing or fanout ECOs at this point.
        source $work/targets.tcl
        set telem [get_ports {csr_prdata_o[24] csr_prdata_o[25] csr_prdata_o[26] csr_prdata_o[27] csr_prdata_o[28] csr_prdata_o[29]}]
        if {[llength $mxm_pc] != 32 || [llength $pc101] != 1 || [llength $telem] != 6} {
            error "Incomplete PC or telemetry target set"
        }
        foreach corner {tt ss} {
            report_checks -corner $corner -path_delay max -through $pc101 -to $telem -digits 4 > $work/${corner}_pc101.rpt
            report_checks -corner $corner -path_delay max -through $mxm_pc -to $telem -digits 4 > $work/${corner}_pc.rpt
            report_checks -corner $corner -path_delay max -to $telem -digits 4 > $work/${corner}_telemetry.rpt
        }
        write_sdc $work/map.sdc
        puts "ASAP7_MAP_STA_DONE area_um2=$cell_area"
        exit
    }
    if {$top ne "groq_lpu_chip_top"} {
        repair_tie_fanout -separation 0.5 TIEHIx1_ASAP7_75t_R/H
        repair_tie_fanout -separation 0.5 TIELOx1_ASAP7_75t_R/L
    }
    set_routing_layers -signal M2-M7 -clock M4-M7
    set_global_routing_layer_adjustment M2-M7 0.25
    if {$cfg_paired} {native_cfg_ports}
    if {$top eq "groq_native_slot"} {
        # Register and complement at the centroid, along the centre channel.
        for {set k 0} {$k<4} {incr k} {
            foreach {offset first} {0 6438 1 3141} {
                set name [format {_%04d_} [expr {$first+$k}]]
                set inst [$block findInst $name]
                if {$inst eq "NULL"} {error "missing cell $name"}
                set rowpos [expr {720+$k*4}]
                $inst setOrient R0
                $inst setLocation [expr {(8180+$offset*65)*54}] [expr {$rowpos*270}]
                $inst setPlacementStatus FIRM
            }
        }
        set_io_pin_constraint -pin_names {clk} -region top:442-449
        for {set i 0} {$i<4} {incr i} {
            foreach {port edge} {data_o top data_i bottom} {
                set pins {}
                for {set j 0} {$j<39 && ($i*39+$j)<144} {incr j} {
                    lappend pins [format {%s[%d]} $port [expr {$i*39+$j}]]
                }
                set x [expr {121+216*$i}]
                set_io_pin_constraint -pin_names $pins -region [format {%s:%d-%d} $edge [expr {$x-68}] [expr {$x+68}]]
            }
        }
    }
    if {$local_ecc} {
        set mid [expr {int($die_h/2)}]
        set_io_pin_constraint -pin_names {clk} -region [format {left:%d-%d} [expr {$mid-3}] [expr {$mid+3}]]
    }
    place_pins -hor_layers M4 -ver_layers M5
    if {$top eq "groq_native_imem" && $compact} {
        global_placement -density $gp_dens -bin_grid_count 128 -timing_driven \
            -timing_driven_net_reweight_overflow {45} -keep_resize_below_overflow 0.1
    } elseif {$top in {groq_native_params groq_native_imem groq_native_kv groq_native_lmem groq_native_lmem7w groq_native_kernel}} {
        global_placement -density $gp_dens -bin_grid_count 128 -timing_driven
    } elseif {$top eq "groq_lpu_chip_top" && [info exists ::env(OR_STABLE_GPL)] && $::env(OR_STABLE_GPL) eq "1"} {
        # Avoid the area jump from retained resizing inside Nesterov.
        # Reweight once while placement is still virtual. Physical repair
        # follows convergence under the same TT/SS timing constraints.
        puts "LPX_GPL phi_max=1.03 reweight=45 keep_resize=0.1"
        global_placement -density $gp_dens -timing_driven -max_phi_coef 1.03 \
            -timing_driven_net_reweight_overflow {45} -keep_resize_below_overflow 0.1
        write_db $work/placed.odb
        write_sdc $work/placed.sdc
    } else {
        global_placement -density $gp_dens -timing_driven
    }
    estimate_parasitics -placement
    repair_design
    if {$top eq "groq_native_imem" && ($compact || $imem_parent)} {
        write_db $work/sized.odb
        write_sdc $work/sized.sdc
        puts "IMEM_SIZED_CHECKPOINT"
        if {[info exists ::env(IMEM_STOP_AT_SIZED)] && $::env(IMEM_STOP_AT_SIZED) eq "1"} {exit}
    }
    detailed_placement
    if {$top eq "groq_native_slot"} {
        source /repo/synth/dc_fm_openroad/native_cfg_placement.tcl
        native_cfg_clock
    } elseif {$local_ecc} {
        source /repo/synth/dc_fm_openroad/native_cfg_placement.tcl
        native_cfg_clock
    } elseif {$cfg_paired} {
        native_cfg_clock
    } elseif {[string match groq_native_* $top]} {
        clock_tree_synthesis -root_buf BUFx8_ASAP7_75t_R \
            -buf_list {BUFx4_ASAP7_75t_R BUFx8_ASAP7_75t_R} -obstruction_aware \
            -sink_clustering_enable -sink_clustering_size 4 -sink_clustering_max_diameter 65
        repair_clock_nets -max_wire_length 80
    } elseif {$has_sram} {
        clock_tree_synthesis -root_buf BUFx8_ASAP7_75t_R -buf_list {BUFx2_ASAP7_75t_R BUFx4_ASAP7_75t_R BUFx8_ASAP7_75t_R} -obstruction_aware
    } else {
        clock_tree_synthesis -root_buf BUFx8_ASAP7_75t_R -buf_list {BUFx2_ASAP7_75t_R BUFx4_ASAP7_75t_R BUFx8_ASAP7_75t_R}
    }
    detailed_placement
    set_propagated_clock [all_clocks]
    estimate_parasitics -placement
    if {[llength [$block getInsts]] > 100000 || [string match groq_native_* $top]} {
        puts "=== OR_POST_CTS_CHECKPOINT top=$top tech=$tech die_side_um=$side period_ns=$period period_ps=$period_ps ==="
        report_design_area
        report_worst_slack -max -digits 4
        report_worst_slack -min -digits 4
        report_tns -digits 4
        write_sdc $work/post_cts.sdc
        write_db $work/post_cts.odb
        if {$native_checkpoint || $cfg_paired} {
            puts "NATIVE_POST_CTS_DONE top=$top"
            exit
        }
    }
    if {$top eq "groq_native_slot"} {
        source /repo/synth/dc_fm_openroad/native_slot_repair.tcl
    } elseif {$local_ecc} {
        set replicas [expr {$::env(OR_LOCAL_ECC) eq "replicas"}]
        set setup_pct [expr {$replicas ? 15 : 50}]
        set slew_pct [expr {$replicas ? 35 : 28}]
        set hold_ps [expr {$replicas ? 60 : 95}]
        repair_timing -setup -max_passes 2 -repair_tns $setup_pct -skip_buffer_removal
        estimate_parasitics -placement
        repair_design -max_wire_length 120 -slew_margin $slew_pct -cap_margin 15
        detailed_placement
        estimate_parasitics -placement
        repair_timing -hold -hold_margin $hold_ps -max_buffer_percent 95
        detailed_placement
        check_placement
    } else {
        set repair_tns 25
        if {[info exists ::env(OR_REPAIR_TNS)]} { set repair_tns $::env(OR_REPAIR_TNS) }
        if {$repair_tns > 0} {
            repair_timing -setup -max_passes 2 -repair_tns $repair_tns
        }
        set repair_hold 1
        if {[info exists ::env(OR_REPAIR_HOLD)]} { set repair_hold $::env(OR_REPAIR_HOLD) }
        if {$repair_hold > 0} {
            set hold_margin_ps 0
            if {[info exists ::env(OR_HOLD_MARGIN_PS)]} { set hold_margin_ps $::env(OR_HOLD_MARGIN_PS) }
            if {![string is double -strict $hold_margin_ps] || $hold_margin_ps < 0} {
                error "OR_HOLD_MARGIN_PS must be nonnegative"
            }
            puts "ASAP7 hold repair margin $hold_margin_ps ps"
            set hold_buffers [expr {[string match groq_native_* $top] ? 90 : 30}]
            repair_timing -hold -hold_margin $hold_margin_ps -max_buffer_percent $hold_buffers
            detailed_placement
            check_placement
        }
        if {$top eq "groq_lpu_chip_top"} {check_placement}
    }
    set grt_iters 40
    if {[llength [$block getInsts]] > 100000} { set grt_iters 15 }
    global_route -guide_file $work/route.guide -congestion_iterations $grt_iters -allow_congestion -verbose
    estimate_parasitics -global_routing
} else {
    error "Unknown OR_TECH=$tech"
}

puts "=== OR_METRICS_BEGIN top=$top tech=$tech die_side_um=$side period_ns=$period ==="
report_design_area
if {$tech eq "asap7"} {
    puts "--- Overall Worst Slack (all corners, ps) ---"
    report_worst_slack -max -digits 4
    report_worst_slack -min -digits 4
    report_tns -digits 4
    puts "--- Corner TT (0.70V 25C, ps) Setup & Hold ---"
    report_checks -path_delay max -corner tt -digits 4
    report_checks -path_delay min -corner tt -digits 4
    puts "--- Corner SS (0.63V 100C, ps) Setup & Hold ---"
    report_checks -path_delay max -corner ss -digits 4
    report_checks -path_delay min -corner ss -digits 4
    set_power_activity -global -activity 0.15 -duty 0.5
    report_power -corner tt -digits 5
} else {
    report_worst_slack -max -digits 4
    report_worst_slack -min -digits 4
    report_tns -digits 4
    report_checks -path_delay max -digits 4
    set_power_activity -global -activity 0.15 -duty 0.5
    report_power -digits 5
}
puts "=== OR_METRICS_END ==="

write_db $work/global.odb
write_sdc $work/global.sdc
write_verilog $work/routed_netlist.v
if {$tech eq "asap7" && ($top eq "groq_lpu_chip_top" || [string match groq_native_* $top])} {
    check_setup -verbose > $work/setup_coverage.rpt
    foreach corner {tt ss} {
        foreach delay {max min} {
            report_checks -corner $corner -path_delay $delay -sort_by_slack -group_count 100 -format summary -digits 4 > $work/${corner}_${delay}.rpt
            set neg [find_timing_paths -corner $corner -path_delay $delay -group_count 100000 -slack_max 0.0]
            puts "ASAP7_NONPOSITIVE corner=$corner delay=$delay count=[llength $neg] group_limit=100000"
        }
    }
    report_check_types -max_slew -max_capacitance -violators > $work/limits.rpt
}
puts "OPENROAD_DONE top=$top tech=$tech"
# Export with the very same estimated RC as the reports above. Reading
# a route guide after reloading the ODB does not recreate that RC.
if {$tech eq "asap7" && $top eq "groq_native_slot" &&
    [info exists ::env(OR_SLOT_VIEWS)] && $::env(OR_SLOT_VIEWS) eq "1"} {
    write_abstract_lef $work/slot.lef
    foreach corner {tt ss} {
        report_checks -corner $corner -path_delay max -digits 4 > $work/${corner}_rc_max.rpt
        report_checks -corner $corner -path_delay min -digits 4 > $work/${corner}_rc_min.rpt
        write_timing_model -corner $corner -cell_name groq_native_slot -library_name native_slot_$corner $work/slot_$corner.lib
    }
    puts "SLOT_ABSTRACT_DONE"
}
exit
