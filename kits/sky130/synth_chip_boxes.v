// The DFFRAM macro as an empty box: 256 words of 32 bits
module RAM256 (
    input         CLK,
    input         EN0,
    input  [3:0]  WE0,
    input  [7:0]  A0,
    input  [31:0] Di0,
    output [31:0] Do0
);
endmodule
