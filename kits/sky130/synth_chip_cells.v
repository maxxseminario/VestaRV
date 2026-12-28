// Storage cells of sky130_fd_sc_hd that dfflibmap does not map: latches, and flops with an asynchronous load

module \$_DLATCH_P_ (input E, input D, output Q);
    sky130_fd_sc_hd__dlxtp_1 _TECHMAP_REPLACE_ (.D(D), .GATE(E), .Q(Q));
endmodule

module \$_DLATCH_N_ (input E, input D, output Q);
    sky130_fd_sc_hd__dlxtn_1 _TECHMAP_REPLACE_ (.D(D), .GATE_N(E), .Q(Q));
endmodule

// The load sets or resets the flop
module \$_ALDFF_PP_ (input C, input L, input AD, input D, output Q);
    sky130_fd_sc_hd__dfbbn_1 _TECHMAP_REPLACE_ (
        .CLK_N(~C), .D(D), .SET_B(~(L & AD)), .RESET_B(~(L & ~AD)), .Q(Q), .Q_N());
endmodule

module \$_ALDFFE_PPP_ (input C, input L, input AD, input E, input D, output Q);
    \$_ALDFF_PP_ _TECHMAP_REPLACE_ (.C(C), .L(L), .AD(AD), .D(E ? D : Q), .Q(Q));
endmodule

module \$_ALDFFE_PNP_ (input C, input L, input AD, input E, input D, output Q);
    \$_ALDFF_PP_ _TECHMAP_REPLACE_ (.C(C), .L(~L), .AD(AD), .D(E ? D : Q), .Q(Q));
endmodule
