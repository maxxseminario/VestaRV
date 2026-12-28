# Yosys script of synth_chip.sh: maps the chip to sky130_fd_sc_hd and reports cells and area, by module and in total
yosys -import
set cells $::env(CELL_LIB)

read_liberty -lib $cells
read_liberty -lib -ignore_miss_func $::env(SRAM_LIB)
read_verilog -lib [file dirname [info script]]/synth_chip_boxes.v
read_verilog MCU.v

# Booth multiplier: abc does not finish on the plain array
synth -top MCU -noabc -booth

# The lpflow cells are for designs with switched supplies
dfflibmap -liberty $cells -dont_use *__lpflow_*
techmap -map [file dirname [info script]]/synth_chip_cells.v
simplemap
abc -liberty $cells -dont_use *__lpflow_*
setundef -zero
opt_clean -purge
tee -o stat_hier.txt stat -liberty $cells

flatten
opt_clean -purge
check -mapped -noinit
select -assert-none {t:$*}
tee -o stat_flat.txt stat -liberty $cells
write_verilog -noattr -noexpr -nohex netlist.v
