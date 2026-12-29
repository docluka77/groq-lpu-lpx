# Keep each pair of CFG pages next to its output edge, with the LUTs in the middle.
proc native_cfg_site {name} {
    set key [string map [list "\\" ""] $name]
    if {[regexp {^stripe\[([0-7])\]\.bank/hard\.depth\[([01])\]\.width\[([0-3])\]\.ram$} $key _ stripe page lane]} {
        set row [expr {$stripe/2}]
        set col [expr {($stripe%2)*12+2*$lane+$page}]
    } elseif {[regexp {^replica\[([0-9]+)\]\.bank/hard\.depth\[0\]\.width\[0\]\.ram$} $key _ replica] && $replica < 16} {
        set row [expr {$replica/4}]
        set col [expr {8+$replica%4}]
    } else {error "Bad CFG macro $name"}
    return [list $col $row]
}

proc native_cfg_ports {} {
    set_io_pin_constraint -pin_names {clk} -region left:373-379
    foreach {port size count} {line_o 128 8 lut_o 32 16} {
        for {set n 0} {$n<$count} {incr n} {
            set pins {}
            for {set bit 0} {$bit<$size} {incr bit} {
                lappend pins [format {%s[%d]} $port [expr {$n*$size+$bit}]]
            }
            if {$port eq "line_o"} {
                set edge [expr {$n%2 ? "right" : "left"}]
                set centre [expr {int(104+181.44*($n/2))}]
                set delta 64
            } else {
                set edge [expr {$n<8 ? "bottom" : "top"}]
                set centre [expr {245+27*($n%4)}]
                set delta 12
            }
            set_io_pin_constraint -pin_names $pins -region [format {%s:%d-%d} $edge [expr {$centre-$delta}] [expr {$centre+$delta}]]
        }
    }
}

proc native_cfg_clock {} {
    clock_tree_synthesis -root_buf BUFx24_ASAP7_75t_R -buf_list {BUFx12_ASAP7_75t_R BUFx24_ASAP7_75t_R} \
        -obstruction_aware -sink_clustering_enable -sink_clustering_size 4 \
        -sink_clustering_max_diameter 72 -distance_between_buffers 100
    repair_clock_nets -max_wire_length 85
}
