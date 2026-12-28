# The 64-sink clock leaf that failed after inserting routed data delays.
# Keep the original pins, clock topology, period and latency constraints.
set leaf [$block findInst clkbuf_13_4119__f_clk]
if {$leaf eq "NULL" || [[$leaf getMaster] getName] ne "BUFx8_ASAP7_75t_R"} {error "Unexpected clock buffer"}
set outnet [[$leaf findITerm Y] getNet]
if {[$outnet getName] ne "clknet_13_4119__leaf_clk" ||
    [llength [$outnet getITerms]] != 65 || [$outnet getSigType] ne "CLOCK"} {error "Different clock leaf"}
set stronger [$db findMaster BUFx16f_ASAP7_75t_R]
if {$stronger eq "NULL" || ![$leaf swapMaster $stronger]} {error "Clock resize failed"}
puts "DOT_CHIP_LEAF_RESIZED [$leaf getName]"
