-- FPGA stand-ins for the boot ROM macro, initialized from an .rcf file so Vivado infers block RAM.

-- === ROM array ===
library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
use std.textio.all;

entity rom_hvt_pg is
    generic (
        AddressBits : integer range 1 to 32 := 12;
        InitFile    : string := "rom.rcf"
    );
    port (
        Q    : out std_logic_vector(31 downto 0);
        CLK  : in  std_logic;
        CEN  : in  std_logic;
        A    : in  std_logic_vector(AddressBits - 1 downto 0);
        EMA  : in  std_logic_vector(2 downto 0);
        PGEN : in  std_logic
    );
end rom_hvt_pg;

architecture fpga of rom_hvt_pg is
    -- Memory array type
    type memoryt is array (0 to 2**AddressBits - 1) of std_logic_vector(31 downto 0);

    -- Loads the array from a file
    impure function init_rom(fname : string) return memoryt is
        variable m      : memoryt := (others => (others => '0'));
        file f          : text;
        variable status : file_open_status;
        variable l      : line;
        variable bv     : bit_vector(31 downto 0);
        variable i      : integer := 0;
    begin
        file_open(status, f, fname, read_mode);
        if status /= open_ok then
            report "rom_hvt_pg: could not open InitFile '" & fname & "', the boot ROM will read as all zeros"
                severity warning;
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
    constant mem : memoryt := init_rom(InitFile);
    signal AdrLat : std_logic_vector(AddressBits - 1 downto 0) := (others => '0');
begin
    -- Read data
    Q <= mem(conv_integer(AdrLat));

    -- Address register
    addr_proc: process (CLK)
    begin
        if rising_edge(CLK) then
            if CEN = '0' then
                AdrLat <= A;
            end if;
        end if;
    end process;
end fpga;

-- === Boot ROM macro ===
library ieee;
use ieee.std_logic_1164.all;

entity rom2k_hvt_pg is
    generic (
        InitFile : string := "rom.rcf"
    );
    port (
        Q    : out std_logic_vector(31 downto 0);
        CLK  : in  std_logic;
        CEN  : in  std_logic;
        A    : in  std_logic_vector(10 downto 0);
        EMA  : in  std_logic_vector(2 downto 0);
        PGEN : in  std_logic
    );
end rom2k_hvt_pg;

architecture fpga of rom2k_hvt_pg is
begin
    -- ROM array of the macro size
    rom: entity work.rom_hvt_pg
        generic map (
            AddressBits => 11,
            InitFile    => InitFile
        )
        port map (
            Q    => Q,
            CLK  => CLK,
            CEN  => CEN,
            A    => A,
            EMA  => EMA,
            PGEN => PGEN
        );
end fpga;
