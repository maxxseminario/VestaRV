# sar_dco_tile.sdc -- SDC fragment for the per-tile SAR DCO clock domain (afeSarDco = true ONLY).
#
# Read AFTER the tile's own mclk / clk_cpu / flash_clk_mem clocks and port budgets, on a channel tile elaborated
# from hart_tile_ptd (genus/hart_tile_pt: GENUS_TILE_SARDCO=1). With the knob off nothing reads this file.
# Design note: ~/work/chip_docs/castalia/sar_dco_domain_20261205.md (section 6 explains every line).
#
# Paths are relative to the tile top (the design named hart_tile_pt after the flow's rename):
#   sdco_dco          OscillatorCurrentStarved black box; ClkOut is the DCO clock
#   sdco              sar_dco.vhd: dividers, glitch-free mux (cmux), sequencer, accumulator, FIFO, frequency meter
#                     (switched domain PD_GATED, with sdco_dco)
#   sdco_aon          sar_dco_aon.vhd: the legacy/fast SAR clock switch and the macro reset driver, ALWAYS-ON (PD_AO with
#                     the anatop_ch macro, cpf/hart_tile_pt_sardco.cpf); three falling-edge mclk flops mask_q/stop_q/fen_q
# Wildcards use '?' for the generate brackets ("MuxGen[0].CG1" -> MuxGen?0?.CG1) so the patterns survive both Genus
# and Innovus bracket handling.
#
# CDC POLICY. The SAR clocks are asynchronous to mclk. Every crossing is enumerated in sar_dco.vhd's header and
# bounded here with set_max_delay -datapath_only (SARDCO_CDC_MAX, one 120 MHz period): synchroniser first stages,
# the Gray FIFO pointers, the FIFO payload, the qualifier-held configuration and the frequency-meter result. No
# blanket clock group is declared by default, so a crossing NOT in this list is still timed (synchronously, and
# pessimistically) and shows up as a violation: that is the constraint-level CDC check. Set
# SARDCO_ASYNC_GROUPS 1 before reading to declare the two clock families asynchronous instead (every crossing then
# becomes unconstrained, the max_delay bounds are dead, and the CDC census is the only check).

if {![info exists SARDCO_DCO_PERIOD]}   { set SARDCO_DCO_PERIOD 8.333 }   ;# 120 MHz design target (owner, option c)
if {![info exists SARDCO_CDC_MAX]}      { set SARDCO_CDC_MAX 8.0 }
if {![info exists SARDCO_SETUP_UNC]}    { set SARDCO_SETUP_UNC 0.30 }
if {![info exists SARDCO_HOLD_UNC]}     { set SARDCO_HOLD_UNC 0.05 }      ;# castalia-hold-margin-plan: +0.05 in SDC
if {![info exists SARDCO_ASYNC_GROUPS]} { set SARDCO_ASYNC_GROUPS 0 }
# Genus 19.1 has no set_max_delay -datapath_only (TUI-64): in synthesis the CDC bounds become false paths (the paths
# are a handful of flop-to-flop hops and need no optimisation), and Innovus / Tempus get the real bounds.
if {[catch {get_db program_short_name} SARDCO_TOOL]} { set SARDCO_TOOL sta }
proc sardco_cdc {args} {
	global SARDCO_TOOL SARDCO_CDC_MAX
	if {$SARDCO_TOOL eq "genus"} { eval set_false_path $args } else { eval set_max_delay $SARDCO_CDC_MAX -datapath_only $args }
}

# ---- clocks --------------------------------------------------------------------------------------------------
# The DCO. 120 MHz is the timing target; the RTL is functionally correct from 20 to 260 MHz (raw DCO above the
# closed rate is legal for the divider and the frequency meter only if a 260 MHz STA corner is added for them:
# set SARDCO_DCO_PERIOD 3.846 for that check).
create_clock -name sar_dco -period $SARDCO_DCO_PERIOD [get_pins sdco_dco/ClkOut]

# DCO / 2^(DCODIV+1): one flop output (sar_dco.vhd ddiv_q). Declared at the fastest setting, DCODIV = 0.
create_generated_clock -name sar_ddiv -source [get_pins sdco_dco/ClkOut] -divide_by 2 [get_pins sdco/ddiv_q_reg/Q]
# MCLK / (2 (MCLKDIV+1)): one flop output (mdiv_q). Declared at MCLKDIV = 0.
create_generated_clock -name sar_mdiv -source [get_ports clk] -divide_by 2 [get_pins sdco/mdiv_q_reg/Q]

# The three glitch-free mux slices (house ClockMuxGlitchFree, one PREICG per slice). Their ECK pins carry exactly
# one source each, and the OR behind them is clk_sar, the sequencer / accumulator / FIFO-write clock.
create_generated_clock -name sar_clk_m  -source [get_pins sdco/mdiv_q_reg/Q] -divide_by 1 [get_pins sdco/cmux/MuxGen?0?.CG1/ECK]
create_generated_clock -name sar_clk_d  -source [get_pins sdco_dco/ClkOut]   -divide_by 1 [get_pins sdco/cmux/MuxGen?1?.CG1/ECK]
create_generated_clock -name sar_clk_dd -source [get_pins sdco/ddiv_q_reg/Q] -divide_by 1 [get_pins sdco/cmux/MuxGen?2?.CG1/ECK]
set_clock_groups -physically_exclusive -group [get_clocks sar_clk_m] -group [get_clocks sar_clk_d] -group [get_clocks sar_clk_dd]

set_clock_uncertainty -setup $SARDCO_SETUP_UNC [get_clocks {sar_dco sar_ddiv sar_mdiv sar_clk_m sar_clk_d sar_clk_dd}]
set_clock_uncertainty -hold  $SARDCO_HOLD_UNC  [get_clocks {sar_dco sar_ddiv sar_mdiv sar_clk_m sar_clk_d sar_clk_dd}]

# ---- static controls -----------------------------------------------------------------------------------------
# DCO En / Freq: written by firmware, static while the oscillator runs (the tile flow also false-paths the ports).
set_false_path -to [get_pins {sdco_dco/En sdco_dco/Freq*}]
set_false_path -to [get_pins sdco_dco/Reset]

# ---- CDC bounds ----------------------------------------------------------------------------------------------
if {$SARDCO_ASYNC_GROUPS} {
	set_clock_groups -asynchronous \
		-group [get_clocks {mclk clk_cpu flash_clk_mem}] \
		-group [get_clocks {sar_dco sar_ddiv sar_mdiv sar_clk_m sar_clk_d sar_clk_dd}]
} else {
	# Synchroniser first stages: every u_sync_* chain in sdco (house sync.vhd, stage_reg[0] is the sampling flop).
	foreach s {go park cls rptr rst_s wptr busy parked ovf miss fmd src div fms fmp rst_d} {
		sardco_cdc -to [get_pins sdco/u_sync_$s/stage_reg?0?*/D]
	}
	# Glitch-free mux: each slice's first enable flop samples the mclk select and the other slices' enables.
	sardco_cdc -to [get_pins sdco/cmux/MuxGen*SYNCDFF0/D]
	# Gray FIFO payload: written >= 2 write edges before the pointer that exposes it reaches the reader.
	sardco_cdc -from [get_cells sdco/fifo_mem_reg*] -to [get_pins sdco/head_q_reg*/D]
	# Qualifier-held configuration (go / park handshake): stable >= 16 mclk before the sequencer re-reads it.
	sardco_cdc -to [get_pins {sdco/step_q_reg*/D sdco/capdly_q_reg*/D sdco/accn_q_reg*/D}]
	# Frequency-meter result: frozen before fm_done toggles; SARDCO samples it >= 2 mclk later.
	sardco_cdc -from [get_cells sdco/fm_c_reg*] -to [get_ports sdco_fm_cnt*]
	# Legacy pattern mask: own re-registered on the falling mclk edge (sdco_aon/mask_q); the AND/OR onto the macro clock
	# pin is a clock-combining structure, not a capture path.
	catch {set_false_path -from [get_cells sdco_aon/mask_q_reg] -to [get_pins tile_pt/gen_macro_channel.chan/afe_sar_clk]}
}

# ---- macro clock combine (sdco_aon, always-on) ---------------------------------------------------------------
# macro_clk = (afe_sar_clk AND NOT mask_q) OR ((lvl_r OR gck) AND fen_q), macro_rst = afe_sar_rst OR sdco_mrst OR stop_q.
# afe_sar_clk is AFE2's mclk-launched legacy pattern and lvl_r the fast sequencer's clear/sample level: both are clock
# WAVEFORMS for the macro, not data, and only ever one is active (OWN handshake). mask_q / fen_q / stop_q change only
# while the pattern they gate is idle (hand-over) or while the macro is held in reset (stop_q leads fen_q by one edge
# when a hart is gated mid-run). No clock-gating or data check on the combine.
set_false_path -from [get_ports {afe_sar_clk afe_sar_rst sdco_mrst}]
set_false_path -from [get_cells {sdco/lvl_r_reg sdco_aon/mask_q_reg sdco_aon/stop_q_reg sdco_aon/fen_q_reg}]
# pd_iso_en is a quasi-static domain control (pwr_ctrl sequencing; the tile flow false-paths the port as well).
set_false_path -from [get_ports pd_iso_en] -to [get_cells sdco_aon/*_reg]
# sdco_own lands on sdco_aon/mask_q_reg and fen_q_reg, FALLING-edge mclk flops: the half-period split would leave it no
# time inside the tile (Genus standalone: -26 ps). Give the outside 10 ns of the 20 ns half period instead.
set_input_delay -clock [get_clocks mclk] 10.0 [get_ports sdco_own]

# ---- resets --------------------------------------------------------------------------------------------------
# The tile resetn asserts asynchronously in every domain and is released into the SAR and DCO domains through
# u_sync_rst_s / u_sync_rst_d; the synchroniser chains themselves take resetn directly (a synchroniser is the one
# place an asynchronous release is harmless). No recovery/removal check across domains.
# -to the cells: resetn reaches only their asynchronous set/clear pins.
set_false_path -from [get_ports resetn] -to [get_cells sdco/u_sync_*/stage_reg*]
set_false_path -from [get_ports resetn] -to [get_cells sdco/cmux/MuxGen*]
