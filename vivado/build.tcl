# AmigaNext Vivado build (non-project mode)
#
#   cd vivado
#   vivado -mode batch -source build.tcl                 A500 core (68000, OCS/ECS)
#   vivado -mode batch -source build.tcl -tclargs aga    A1200 core (68020, AGA)
#   (in the Vivado Tcl Shell instead: source build.tcl, or source build_aga.tcl)
#
# Output: build/amiganext.bit or build_aga/amiganext_aga.bit (see README).  Needs Vivado 2020.2 or newer (free Standard/WebPACK edition
# covers the XC7A35T).  Build the firmware first (fw/Makefile) or use the
# fw/build/fw.hex committed in the repository.

set start_dir [pwd]
# start from nothing: in the Tcl Shell, sources and defines from the previous
# build stay in memory, so an A500 build after an AGA one came out as AGA
catch {close_design -quiet}
catch {close_project -quiet}
set part xc7a35tcsg324-2
set aga  [expr {[llength $argv] > 0 && [lindex $argv 0] eq "aga"}]
set name [expr {$aga ? "amiganext_aga" : "amiganext"}]
set root [file normalize [file dirname [info script]]/..]
set out  [file normalize [file dirname [info script]]/[expr {$aga ? "build_aga" : "build"}]]
file mkdir $out

# ---- the version as the UserID in the .bit header, two digits per part:
# 0.12.80 -> 00128000, 0.12.80.1 -> 00128001.  The Next's firmware (TBBLUE.FW
# 1.48 on) compares it with the core in flash to offer an update.
proc core_userid {ver} {
	if {![regexp {^[0-9]{1,2}(\.[0-9]{1,2}){2,3}$} $ver]} {
		error "fw/main.c: version \"$ver\" does not fit a UserID: need a.b.c or a.b.c.d, each 0-99"
	}
	set parts [split $ver .]
	if {[llength $parts] == 3} { lappend parts 0 }
	set id ""
	foreach p $parts { append id [format %02d [scan $p %d]] }
	return $id
}

# ---- the Next's cores screen shows the name in core.cfg: keep the firmware
# version (fw/main.c) on the end of it, e.g. "Amiga A500 0.12.15"
set fh [open $root/fw/main.c r]; set fwsrc [read $fh]; close $fh
if {![regexp {#define VERSION "NEXTAmiga ([^"]+)"} $fwsrc -> fwver]} {
	error "fw/main.c: no #define VERSION \"NEXTAmiga x.y.z\""
}
set userid [core_userid $fwver]
set cfgfile $root/sdcard/machines/[expr {$aga ? "amigaaga" : "amiga"}]/core.cfg
set fh [open $cfgfile r]; fconfigure $fh -translation binary; set cfgtxt [read $fh]; close $fh
if {[regexp -line {^name=([^\r\n]*)} $cfgtxt -> corename]} {
	regsub {\s+[0-9]+(\.[0-9]+)+\s*$} $corename "" corename
	regsub -line {^name=[^\r\n]*} $cfgtxt "name=$corename $fwver" newtxt
	if {$newtxt ne $cfgtxt} {
		set fh [open $cfgfile w]; fconfigure $fh -translation binary; puts -nonewline $fh $newtxt; close $fh
	}
	puts "core.cfg: name=$corename $fwver"
}

# ---- sources
set minimig [glob $root/rtl/minimig/*.v]
read_verilog $minimig
read_verilog $root/next/dpram.v    ;# not dpram.vhd: see next/dpram.v
if {$aga} {
	# TG68K 68020 (VHDL) replaces fx68k
	read_vhdl [list $root/rtl/tg68k/TG68K_Pack.vhd $root/rtl/tg68k/TG68K_ALU.vhd $root/rtl/tg68k/TG68KdotC_Kernel.vhd]
	read_verilog $root/next/cpu_tg68k.v
	# CD32: MiSTer's Akiko, its host bridge, NVRAM and the CD audio FIFO
	read_verilog -sv [glob $root/rtl/cd32/*.v]
	read_verilog $root/next/cd32.v
	read_verilog $root/next/cache_ram.v
	# the Pi Zero as a memory board
	read_verilog $root/next/pi_bridge.v
	set defines [list AMIGA_AGA]
} else {
	read_verilog -sv [list \
		$root/rtl/fx68k/fx68k.sv \
		$root/rtl/fx68k/fx68kAlu.sv \
		$root/rtl/fx68k/uaddrPla.sv ]
	read_verilog $root/next/cpu68k.v
	set defines [list]
}
read_verilog [list \
	$root/next/amiganext_top.v \
	$root/next/amiganext_core.v \
	$root/next/clocks.v \
	$root/next/sram_ctrl.v \
	$root/next/linedoubler.v \
	$root/next/hdmi_576p.v \
	$root/next/hdmi_mode.v \
	$root/next/host_ide.v \
	$root/next/next_io.v \
	$root/next/audio_filter.v \
	$root/next/drive_click.v \
	$root/next/host_soc.v \
	$root/next/picorv32.v \
	$root/next/osd.v \
	$root/next/stubs.v \
	$root/next/denise_colortable_ram_mf.v ]
# HDMI packets (hdl-util/hdmi, MIT) and the transmitter
read_verilog -sv [glob $root/next/hdmi/*.sv]

# ROM/RAM images read with $readmem*: fx68k microcode and the firmware
foreach f [list $root/rtl/fx68k/microrom.mem $root/rtl/fx68k/nanorom.mem] { file copy -force $f $out/ }
# the newer of a local firmware build and the committed one, so an old
# fw/build/fw.hex can't hide an updated fw/fw.hex
set fwhex $root/fw/fw.hex
if {[file exists $root/fw/build/fw.hex] && [file mtime $root/fw/build/fw.hex] > [file mtime $fwhex]} {
	set fwhex $root/fw/build/fw.hex
}
puts "firmware: $fwhex"
file copy -force $fwhex $out/fw.hex
read_mem [list $out/microrom.mem $out/nanorom.mem $out/fw.hex]

read_xdc $root/vivado/amiganext_ks3.xdc

# Vivado looks for $readmem files relative to the run directory
cd $out

# ---- synthesis
set synth_args [list -top amiganext_top -part $part -include_dirs [list $root/rtl/minimig $root/rtl/fx68k] \
	-flatten_hierarchy rebuilt -directive Default]
if {[llength $defines]} { lappend synth_args -verilog_define {*}$defines }
set_property -quiet verilog_define $defines [current_fileset]
synth_design {*}$synth_args
write_checkpoint -force $out/post_synth.dcp
report_utilization -file $out/utilization_synth.rpt

# ---- implementation
opt_design
place_design
phys_opt_design
route_design
write_checkpoint -force $out/post_route.dcp
report_utilization    -file $out/utilization.rpt
report_utilization -hierarchical -hierarchical_depth 4 -file $out/utilization_hier.rpt
report_timing_summary -file $out/timing.rpt -max_paths 20
report_drc            -file $out/drc.rpt

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "AmigaNext: worst setup slack $wns ns"
if {$wns < 0} { puts "WARNING: timing not met, see build/timing.rpt" }

# ---- bitstream
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property BITSTREAM.CONFIG.USERID 0x$userid [current_design]
write_bitstream -force $out/$name.bit
puts "AmigaNext: version $fwver, UserID $userid"
puts "AmigaNext: wrote $out/$name.bit ([expr {$aga ? {AGA core} : {A500 core}}])"
close_design -quiet

# back to where we started, so the Tcl Shell can run the next build
cd $start_dir
