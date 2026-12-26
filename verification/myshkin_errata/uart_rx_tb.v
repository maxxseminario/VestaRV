// Myshkin UART0 netlist: one byte at each phase of the clock, in steps of 20 ps. BIT is the bit time in ns.
`timescale 1ns/1ps
module uart_rx_tb;
    reg        clk = 0, resetn = 0, en_mem = 1, rx = 1;
    reg  [3:0] wen  = 4'hF;
    reg  [7:2] addr = 0;
    reg [31:0] data = 0;
    reg  [7:0] sent = 8'hA5;
    integer    p, b, good = 0, lost = 0, wrong = 0, flagged = 0;

    always #25 clk = ~clk;

    UART dut (.clk(clk), .clk_clone1(clk), .clk_mem(clk), .resetn(resetn), .en_mem(en_mem), .wen(wen),
              .addr_periph(addr), .write_data(data), .RX_IN(rx));
    initial $sdf_annotate("uart0.sdf", dut, , "sdf.log", "MAXIMUM");

    task access(input [5:0] slot, input [31:0] value, input write);
        begin
            @(negedge clk) #5 en_mem = 0; wen = write ? 4'h0 : 4'hF; addr = slot; data = value;
            @(negedge clk) #5 en_mem = 1; wen = 4'hF;
            repeat (2) @(negedge clk);
        end
    endtask

    // The netlist stores the receive byte and its flags inverted
    initial begin
        #400 resetn = 1;
        #400 access(2, 0, 1);
        access(0, 32'h20, 1);
        for (p = 0; p < 2500; p = p + 1) begin
            access(3, 0, 0);
            access(1, 0, 0);
            @(posedge clk) #(0.02 * p) rx = 0;
            #`BIT;
            for (b = 0; b < 8; b = b + 1) begin
                rx = sent[b];
                #`BIT;
            end
            rx = 1;
            #9000;
            if (dut.USR_RCIF !== 1'b0) lost = lost + 1;
            else if (dut.UART_RX === ~sent) good = good + 1;
            else begin
                wrong = wrong + 1;
                if (dut.USR_FEF !== 1'b1) flagged = flagged + 1;
            end
        end
        $display("UART_RX bit %0.1f ns: good %0d, lost %0d, wrong %0d, framing flag on %0d",
                 `BIT, good, lost, wrong, flagged);
        $finish;
    end
endmodule
