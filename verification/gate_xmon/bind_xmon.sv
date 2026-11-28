// B23 (2026-11-28): bind the X-collapse monitor into every instance of the
// netlist's module MCU. Elaborated as a second top: `-top bind_xmon` (xrun) or
// `work.bind_xmon` (xmelab). See xmon.sv.
`timescale 1ns/1ps
module bind_xmon;
  bind MCU xmon xmon_i();
endmodule
