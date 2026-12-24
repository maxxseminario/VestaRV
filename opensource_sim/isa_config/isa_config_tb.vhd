-- VestaRV: decode probe for the ISA switches
-- Prints whether the decoders accept one instruction of each optional feature
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.constants.all;

entity isa_config_tb is
    generic (
        ENABLE_MUL        : boolean := false;
        ENABLE_DIV        : boolean := false;
        ENABLE_ATOMICS    : boolean := false;
        ENABLE_COMPRESSED : boolean := false;
        ENABLE_BITMANIP   : boolean := false;
        ENABLE_ZICOND     : boolean := false;
        ENABLE_ZCB        : boolean := false;
        ENABLE_ZIMOP      : boolean := false;
        ENABLE_ZIHINT     : boolean := false;
        ENABLE_ZIHPM      : boolean := false;
        ENABLE_ZAWRS      : boolean := false;
        ENABLE_ZABHA      : boolean := false;
        ENABLE_ZACAS      : boolean := false;
        ENABLE_ZICBOZ     : boolean := false;
        ENABLE_ZCMP       : boolean := false;
        ENABLE_ZCMT       : boolean := false;
        ENABLE_ZBKB       : boolean := false;
        ENABLE_ZBKC       : boolean := false;
        ENABLE_ZBKX       : boolean := false;
        ENABLE_ZKN        : boolean := false;
        ENABLE_ZFINX      : boolean := false;
        ENABLE_TRAPCSR    : boolean := false;
        ENABLE_UMODE      : boolean := false;
        ENABLE_PMP        : boolean := false;
        ENABLE_DEBUG      : boolean := false
    );
end entity;

architecture sim of isa_config_tb is
    -- === Constants and types ===
    -- Feature switches of the decoder
    constant isa : isa_t := (
        mul        => ENABLE_MUL,
        div        => ENABLE_DIV,
        atomics    => ENABLE_ATOMICS,
        compressed => ENABLE_COMPRESSED,
        bitmanip   => ENABLE_BITMANIP,
        zicond     => ENABLE_ZICOND,
        zcb        => ENABLE_ZCB,
        zimop      => ENABLE_ZIMOP,
        zihint     => ENABLE_ZIHINT,
        zihpm      => ENABLE_ZIHPM,
        zawrs      => ENABLE_ZAWRS,
        zabha      => ENABLE_ZABHA,
        zacas      => ENABLE_ZACAS,
        zicboz     => ENABLE_ZICBOZ,
        zcmp       => ENABLE_ZCMP,
        zcmt       => ENABLE_ZCMT,
        zbkb       => ENABLE_ZBKB,
        zbkc       => ENABLE_ZBKC,
        zbkx       => ENABLE_ZBKX,
        zkn        => ENABLE_ZKN,
        zfinx      => ENABLE_ZFINX,
        trapcsr    => ENABLE_TRAPCSR,
        umode      => ENABLE_UMODE,
        pmp        => ENABLE_PMP,
        debug      => ENABLE_DEBUG
    );

    -- One instruction to try, with its name
    type probe_t is record
        name  : string(1 to 10);
        instr : std_logic_vector(31 downto 0);
    end record;
    type probe_array_t is array (natural range <>) of probe_t;

    -- One instruction for each feature
    constant PROBES : probe_array_t := (
        ("add       ", x"003100B3"),
        ("mul       ", x"023100B3"),
        ("div       ", x"023140B3"),
        ("amoadd.w  ", x"003120AF"),
        ("sh1add    ", x"203120B3"),
        ("rol       ", x"603110B3"),
        ("clmul     ", x"0A3110B3"),
        ("pack      ", x"083140B3"),
        ("xperm8    ", x"283140B3"),
        ("aes32esi  ", x"223100B3"),
        ("sha256sum0", x"10011093"),
        ("czero.eqz ", x"0E3150B3"),
        ("fadd.s    ", x"003100D3"),
        ("c.add     ", x"0000908A"),
        ("c.lbu     ", x"00008080"),
        ("cm.push   ", x"0000B842"),
        ("cm.jt     ", x"0000A002"),
        ("mop.r.0   ", x"81C140F3"),
        ("amoadd.b  ", x"003100AF"),
        ("amocas.w  ", x"283120AF"),
        ("wrs.nto   ", x"00D00073"),
        ("cbo.zero  ", x"0041200F"),
        ("pause     ", x"0100000F"),
        ("jvt       ", x"017020F3"),
        ("fcsr      ", x"003020F3"),
        ("mepc      ", x"341020F3"),
        ("mret      ", x"30200073"),
        ("pmpcfg0   ", x"3A0020F3"),
        ("dcsr      ", x"7B0020F3")
    );

    -- === Signal declarations ===
    signal instr      : std_logic_vector(31 downto 0) := (others => '0');
    signal decoded    : std_logic_vector(31 downto 0) := (others => '0');
    signal trap       : std_logic;
    signal pause_hint : std_logic;
begin
    -- === Decoders under test ===
    -- Compressed decoder, only when the feature is on
    gen_cdec: if isa.compressed generate
        c_dec_inst: entity work.c_dec
            generic map (isa => isa)
            port map (
                resetn        => '1',
                instr_in      => instr,
                instr_out     => decoded,
                is_compressed => open
            );
    end generate;

    -- Pass the instruction on when there is no compressed decoder
    gen_no_cdec: if not isa.compressed generate
        decoded <= instr;
    end generate;

    -- Main decoder
    dut: entity work.maindec
        generic map (isa => isa)
        port map (
            resetn     => '1',
            op         => decoded(6 downto 0),
            funct3     => decoded(14 downto 12),
            funct7     => decoded(31 downto 25),
            imm12      => decoded(31 downto 20),
            mask       => "00",
            debug_mode => '1',
            pause_hint => pause_hint,
            trap       => trap
        );

    -- === Test sequence ===
    -- Prints whether each instruction is accepted
    main_proc: process
        variable l        : line;
        variable accepted : boolean;
    begin
        for i in PROBES'range loop
            instr <= PROBES(i).instr;
            wait for 1 ns;
            accepted := trap = '0';
            if PROBES(i).name = "pause     " then
                accepted := pause_hint = '1';
            end if;
            write(l, string'("DECODE ") & PROBES(i).name & " " & boolean'image(accepted));
            writeline(output, l);
        end loop;
        wait;
    end process;
end architecture;