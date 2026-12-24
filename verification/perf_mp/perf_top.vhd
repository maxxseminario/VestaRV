-- VestaRV: top level for the multi-hart performance runs
-- Runs riscv_tb with one fixed image name beside a performance monitor
entity perf_top is
    generic (
        -- Stall setting, and the address window that the monitor reports
        STALL_D  : natural := 0;
        PRINT_LO : natural;
        PRINT_HI : natural
    );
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
