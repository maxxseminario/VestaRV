// =============================================================================
// xmon.sv -- B23 (2026-11-28): gate-sim GLOBAL-CLOCK X-COLLAPSE DETECTOR.
//
// Bound into the netlist's module MCU by bind_xmon.sv (one instance per MCU, so
// one per chip under test).  Watches SYSTEM0's five clock/reset outputs --
//   mclk_out, smclk_out, resetn_sys, clk_hfxt_out, clk_lfxt_out
// -- which are exactly the five nets that went X together in the 2026-07-19
// collapse (genus_mp_wound/log/WOUND_xcollapse_evidence.txt, s13: all five X on
// the same 100 ns sample, resetn_por still 1).
//
// WHAT IT DOES
//   * arms at ARM_NS (default 50 us: power-up X on the clock-select flops and the
//     oscillator start-up are legitimately X before that; B1 measured the fp20
//     netlist silent from 50 us on);
//   * on the FIRST X after arming prints the per-signal picture plus the clock
//     mux selects and the reset chain state (which is what diagnosed B1's E8 in
//     one trace), and the last RING transitions of the five-bit vector before it
//     (causal order under SDF, the M9b first-X idea without a VCD);
//   * if the group is STILL X HOLD_NS later (default 1 us) prints
//     "XMON COLLAPSE ... -- ending run" and $finish-es.  A dead chip therefore
//     stops ~1 us after the collapse instead of riding 100 ms of simulated time
//     to the bench watchdog (that ride is 10-90 min of wall clock under SDF);
//   * reports RECOVERY (all five definite again) so a transient X is visible but
//     does not end the run -- a brief X on a glitch-free mux hand-over is not a
//     collapse; persistence is the criterion;
//   * a `final` summary line, so a clean run says "XMON SUMMARY first-X events=0".
//
// WHY A VERILOG BIND AND NOT A VHDL PROCESS IN riscv_tb_gate.vhd: xmelab 20.09
// crashes (*F,INTERR) on a VHDL-2008 external name that crosses into a Verilog
// scope (measured, riscv_tb_gate.vhd header, Y12).  The bench's own VHDL cannot
// see inside the netlist; a SystemVerilog `bind` into module MCU can, and it is
// elaborated as a second top (`-top bind_xmon` / `work.bind_xmon`) without any
// change to the bench or the netlist.  The runner patch is one line.
//
// Lineage: B1's verification/clock_xcollapse/xmon.sv (ARM 50 us, HOLD 20 us,
// edge-triggered hold check).  B23 changes: HOLD 1 us (the backlog criterion),
// a POLLED persistence check (an edge-triggered `always @(posedge inx) #HOLD`
// misses a second X entry while it is still waiting on the first), the
// transition ring, and the final summary.  Message tokens are kept identical
// (XMON FIRST-X / RECOVERED / COLLAPSE) so one grep reads both kits' logs.
// =============================================================================
`timescale 1ns/1ps
module xmon #(parameter real ARM_NS  = 50000.0,   // arm after power-up / osc start
              parameter real HOLD_NS = 1000.0,    // persistent-X budget: 1 us
              parameter int  RING    = 32) ();
  wire mclk  = system0.mclk_out;
  wire smclk = system0.smclk_out;
  wire rstn  = system0.resetn_sys;
  wire hfxt  = system0.clk_hfxt_out;
  wire lfxt  = system0.clk_lfxt_out;
  wire [4:0] v = {mclk, smclk, rstn, hfxt, lfxt};

  reg      armed = 0;
  reg      inx   = 0;          // currently some watched signal is X/Z
  realtime t_first = 0, t_x_enter = 0, t_xsum = 0;
  integer  nx = 0;             // number of X entries after arming

  // transition ring of the five-bit vector (time, value), dumped at first X
  realtime  r_t [0:RING-1];
  reg [4:0] r_v [0:RING-1];
  integer   r_n = 0;

  initial begin
    #(ARM_NS);
    armed = 1;
    $display("XMON armed at %t : mclk=%b smclk=%b resetn_sys=%b clk_hfxt=%b clk_lfxt=%b (HOLD %0.0f ns)",
             $realtime, mclk, smclk, rstn, hfxt, lfxt, HOLD_NS);
  end

  task dump_ring;
    integer i, k;
    begin
      $display("XMON RING: last %0d transitions of {mclk,smclk,resetn_sys,clk_hfxt,clk_lfxt} before the first X",
               (r_n < RING) ? r_n : RING);
      for (i = (r_n < RING) ? 0 : r_n - RING; i < r_n; i = i + 1) begin
        k = i % RING;
        $display("XMON RING  %t  %b", r_t[k], r_v[k]);
      end
    end
  endtask

  always @(v) begin
    r_t[r_n % RING] = $realtime; r_v[r_n % RING] = v; r_n = r_n + 1;
    if (armed) begin
      if (^v === 1'bx) begin
        if (!inx) begin
          inx = 1; nx = nx + 1; t_x_enter = $realtime;
          if (nx == 1) t_first = $realtime;
          $display("XMON FIRST-X #%0d at %t : mclk=%b smclk=%b resetn_sys=%b clk_hfxt=%b clk_lfxt=%b  (mclk_sel=%b smclk_sel=%b wdt_rst_req=%b resetn_sync=%b resetn_por=%b)",
                   nx, $realtime, mclk, smclk, rstn, hfxt, lfxt,
                   system0.mclk_mux.Sel, system0.smclk_mux.Sel, system0.wdt_rst_req, system0.resetn_sync, system0.resetn_por);
          if (nx == 1) dump_ring;
        end
      end else if (inx) begin
        inx = 0; t_xsum = t_xsum + ($realtime - t_x_enter);
        $display("XMON RECOVERED at %t after %0.1f ns : mclk=%b smclk=%b resetn_sys=%b clk_hfxt=%b clk_lfxt=%b",
                 $realtime, $realtime - t_x_enter, mclk, smclk, rstn, hfxt, lfxt);
      end
    end
  end

  // Persistence watchdog, POLLED at HOLD_NS/8 so no X entry can be missed:
  // fires when the group has been continuously X for >= HOLD_NS.
  always #(HOLD_NS / 8.0) begin
    if (armed && inx && ($realtime - t_x_enter) >= HOLD_NS) begin
      $display("XMON COLLAPSE at %t : X on {mclk,smclk,resetn_sys,clk_hfxt,clk_lfxt}=%b for %0.0f ns since %t (first X #%0d) -- ending run",
               $realtime, v, $realtime - t_x_enter, t_x_enter, nx);
      $display("XMON SUMMARY first-X events=%0d first=%t collapse=%t", nx, t_first, $realtime);
      $finish;
    end
  end

  final begin
    if (nx == 0) $display("XMON SUMMARY first-X events=0 (clock group never X after %0.0f ns)", ARM_NS);
    else         $display("XMON SUMMARY first-X events=%0d first=%t total X time=%0.1f ns", nx, t_first, t_xsum + (inx ? $realtime - t_x_enter : 0.0));
  end
endmodule
