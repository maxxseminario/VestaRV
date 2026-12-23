-- verification/perf_mp: top wrapper. Binds the (timeout-patched) riscv_tb to one fixed image path so ONE snapshot
-- serves every run: each run's cwd supplies its own ../rcf/. perf_mon sits beside the testbench and is purely an
-- observer unless its STALL_D generic is set.
entity perf_top is
    generic (
        STALL_D  : natural := 0;
        PRINT_LO : natural;
        PRINT_HI : natural
    );  -- window from layout.py via build.sh
end perf_top;
architecture behavioral of perf_top is
begin
    -- Testbench with the chip
    uut: entity work.riscv_tb generic map (TEST_FILE => "../rcf/xxxxxxxxxxxxxxperf.rcf");

    -- Measurement monitor
    mon: entity work.perf_mon
        generic map (
            STALL_D  => STALL_D,
            PRINT_LO => PRINT_LO,
            PRINT_HI => PRINT_HI
        );
end architecture;
