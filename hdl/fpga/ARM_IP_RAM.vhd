-- FPGA stand-ins for the single-port SRAM macros, written so Vivado infers block RAM.
-- Unlike the simulation model, PGEN does not clear the array: no block RAM can do that.

-- === RAM array ===
library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
use std.textio.all;

entity ARM_IP_RAM is
    generic (
        AddressBits     : integer range 1 to 32 := 12;
        DefaultBitValue : std_logic := '0';
        INIT_FILE       : string := ""
    );
    port (
        Q    : out std_logic_vector(31 downto 0);
        CLK  : in  std_logic;
        CEN  : in  std_logic;
        WEN  : in  std_logic_vector(3 downto 0);
        A    : in  std_logic_vector(AddressBits - 1 downto 0);
        D    : in  std_logic_vector(31 downto 0);
        EMA  : in  std_logic_vector(2 downto 0);
        GWEN : in  std_logic;
        RETN : in  std_logic;
        PGEN : in  std_logic
    );
end ARM_IP_RAM;

architecture fpga of ARM_IP_RAM is
    -- Memory array type
    type memoryt is array (0 to 2**AddressBits - 1) of std_logic_vector(31 downto 0);

    -- Loads the array from a file, if one is named
    impure function init_mem(fname : string) return memoryt is
        variable m      : memoryt := (others => (others => DefaultBitValue));
        file f          : text;
        variable status : file_open_status;
        variable l      : line;
        variable bv     : bit_vector(31 downto 0);
        variable i      : integer := 0;
    begin
        if fname = "" then
            return m;
        end if;
        file_open(status, f, fname, read_mode);
        if status /= open_ok then
            report "ARM_IP_RAM: could not open INIT_FILE '" & fname & "'" severity warning;
            return m;
        end if;
        while not endfile(f) and i < m'length loop
            readline(f, l);
            read(l, bv);
            m(i) := to_stdlogicvector(bv);
            i := i + 1;
        end loop;
        file_close(f);
        return m;
    end function;

    -- Array and registered address
    signal mem    : memoryt := init_mem(INIT_FILE);
    signal AdrLat : std_logic_vector(AddressBits - 1 downto 0) := (others => '0');
begin
    -- Read data
    Q <= mem(conv_integer(AdrLat));

    -- Byte writes and address register
    write_proc: process (CLK)
    begin
        if rising_edge(CLK) then
            if CEN = '0' then
                AdrLat <= A;
                if GWEN = '0' then
                    for b in 0 to 3 loop
                        if WEN(b) = '0' then
                            mem(conv_integer(A))(8*b + 7 downto 8*b) <= D(8*b + 7 downto 8*b);
                        end if;
                    end loop;
                end if;
            end if;
        end if;
    end process;
end fpga;

-- === Large SRAM macro ===
library ieee;
use ieee.std_logic_1164.all;

entity sram1p16k_hvt_pg is
    generic (
        INIT_FILE : string := ""
    );
    port (
        Q    : out std_logic_vector(31 downto 0);
        CLK  : in  std_logic;
        CEN  : in  std_logic;
        WEN  : in  std_logic_vector(3 downto 0);
        A    : in  std_logic_vector(11 downto 0);
        D    : in  std_logic_vector(31 downto 0);
        EMA  : in  std_logic_vector(2 downto 0);
        GWEN : in  std_logic;
        RETN : in  std_logic;
        PGEN : in  std_logic
    );
end sram1p16k_hvt_pg;

architecture fpga of sram1p16k_hvt_pg is
begin
    -- RAM array of the macro size
    RAM: entity work.ARM_IP_RAM
        generic map (
            AddressBits => 12,
            INIT_FILE   => INIT_FILE
        )
        port map (
            Q    => Q,
            CLK  => CLK,
            CEN  => CEN,
            WEN  => WEN,
            A    => A,
            D    => D,
            EMA  => EMA,
            GWEN => GWEN,
            RETN => RETN,
            PGEN => PGEN
        );
end fpga;

-- === Small SRAM macro ===
library ieee;
use ieee.std_logic_1164.all;

entity sram1p8k_hvt_pg is
    port (
        Q    : out std_logic_vector(31 downto 0);
        CLK  : in  std_logic;
        CEN  : in  std_logic;
        WEN  : in  std_logic_vector(3 downto 0);
        A    : in  std_logic_vector(10 downto 0);
        D    : in  std_logic_vector(31 downto 0);
        EMA  : in  std_logic_vector(2 downto 0);
        GWEN : in  std_logic;
        RETN : in  std_logic;
        PGEN : in  std_logic
    );
end sram1p8k_hvt_pg;

architecture fpga of sram1p8k_hvt_pg is
begin
    -- RAM array of the macro size
    RAM: entity work.ARM_IP_RAM
        generic map (
            AddressBits => 11
        )
        port map (
            Q    => Q,
            CLK  => CLK,
            CEN  => CEN,
            WEN  => WEN,
            A    => A,
            D    => D,
            EMA  => EMA,
            GWEN => GWEN,
            RETN => RETN,
            PGEN => PGEN
        );
end fpga;
