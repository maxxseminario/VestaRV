-- VestaRV: simulation models of the memory macros used by the MCU
-- Tracked stand-ins for vendor models that are not in the repository

-- === Memory model ===
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use STD.TEXTIO.ALL;

-- Shared model: active-low controls and a one-cycle registered read
entity mem_macro_sim is
    generic (
        AddressBits : integer range 1 to 32 := 11;
        Writable    : boolean := true;
        -- Image file, one binary word per line, or empty for all zeros
        InitFile    : string := ""
    );
    port (
        Q    : out std_logic_vector(31 downto 0);
        CLK  : in  std_logic;
        CEN  : in  std_logic;
        WEN  : in  std_logic_vector(3 downto 0);
        A    : in  std_logic_vector(AddressBits - 1 downto 0);
        D    : in  std_logic_vector(31 downto 0);
        GWEN : in  std_logic;
        PGEN : in  std_logic
    );
end mem_macro_sim;

architecture behavioural of mem_macro_sim is
    -- Memory array type
    type memory_t is array (0 to 2 ** AddressBits - 1) of std_logic_vector(31 downto 0);
begin
    -- One process: a second driver on the array would turn its bits to X
    macro: process
        variable mem        : memory_t := (others => (others => '0'));
        variable adr_lat    : natural := 0;
        file     image_file : TEXT;
        variable open_status : FILE_OPEN_STATUS;
        variable image_line : LINE;
        variable word_bits  : BIT_VECTOR(31 downto 0);
        variable ok         : boolean;
        variable i          : integer;

        -- Drives the output, unknown while power is gated
        procedure drive_q is
        begin
            if PGEN = '0' then
                Q <= mem(adr_lat);
            else
                Q <= (others => 'X');
            end if;
        end procedure;
    begin
        -- Loads the image once; a file that does not open is an error
        if InitFile /= "" then
            file_open(open_status, image_file, InitFile, READ_MODE);
            assert open_status = OPEN_OK
                report "mem_macro_sim: cannot open code file """ & InitFile & """ (" &
                       FILE_OPEN_STATUS'image(open_status) & ")." &
                       " A hermetic run reaches its image through runfiles; check the data dependency on the image " &
                       "target."
                severity failure;

            -- Reads one word per line
            i := 0;
            while not endfile(image_file) loop
                -- Stops at the end of the array
                assert i <= 2 ** AddressBits - 1
                    report "mem_macro_sim: the code file """ & InitFile & """ has more than "
                         & integer'image(2 ** AddressBits) & " lines, which is deeper than this "
                         & integer'image(AddressBits) & "-bit macro. Rebuild the image at the macro's depth."
                    severity failure;
                exit when i > 2 ** AddressBits - 1;

                readline(image_file, image_line);
                read(image_line, word_bits, ok);
                assert ok
                    report "mem_macro_sim: line " & integer'image(i + 1) & " of """ & InitFile
                         & """ is not a 32-bit binary word."
                    severity failure;
                mem(i) := To_StdLogicVector(word_bits);
                i := i + 1;
            end loop;
            file_close(image_file);
        end if;

        drive_q;

        -- Clocked reads and byte writes
        loop
            wait on CLK, PGEN;
            if rising_edge(CLK) and CEN = '0' then
                if Writable and GWEN = '0' then
                    for b in 0 to 3 loop
                        if WEN(b) = '0' then
                            mem(to_integer(unsigned(A)))(8 * b + 7 downto 8 * b) := D(8 * b + 7 downto 8 * b);
                        end if;
                    end loop;
                end if;
                adr_lat := to_integer(unsigned(A));
            end if;
            drive_q;
        end loop;
    end process macro;
end behavioural;

-- === Boot ROM macro ===
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

-- Boot ROM
entity rom2k_hvt_pg is
    port (
        Q    : out std_logic_vector(31 downto 0);
        CLK  : in  std_logic;
        CEN  : in  std_logic;
        A    : in  std_logic_vector(10 downto 0);
        EMA  : in  std_logic_vector(2 downto 0);
        PGEN : in  std_logic
    );
end rom2k_hvt_pg;

library work;
use work.rom_image_pkg.all;

-- The image path comes from a package because the MCU passes no generic
architecture behavioural of rom2k_hvt_pg is
begin
    -- Read-only memory with the boot image
    rom: entity work.mem_macro_sim
        generic map (
            AddressBits => 11,
            Writable    => false,
            InitFile    => ROM_IMAGE_PATH
        )
        port map (
            Q    => Q,
            CLK  => CLK,
            CEN  => CEN,
            WEN  => "1111",
            A    => A,
            D    => (others => '0'),
            GWEN => '1',
            PGEN => PGEN
        );
end behavioural;

-- === Large RAM macro ===
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

-- Single-port RAM for the shared banks and the NPU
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

architecture behavioural of sram1p16k_hvt_pg is
begin
    -- Preloading is not supported, so a set image path is an error
    assert INIT_FILE = ""
        report "sram1p16k_hvt_pg (opensource_sim model): INIT_FILE is set, but this model is not wired to load one. "
             & "Use hdl/common/sim/ARM_IP_RAM.vhd, or pass the path through to mem_macro_sim's InitFile and prove it."
        severity failure;

    -- Writable memory of the macro size
    ram: entity work.mem_macro_sim
        generic map (
            AddressBits => 12,
            Writable    => true
        )
        port map (
            Q    => Q,
            CLK  => CLK,
            CEN  => CEN,
            WEN  => WEN,
            A    => A,
            D    => D,
            GWEN => GWEN,
            PGEN => PGEN
        );
end behavioural;

-- === Small RAM macro ===
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

-- Single-port RAM for the tightly coupled memory of each hart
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

architecture behavioural of sram1p8k_hvt_pg is
begin
    -- Writable memory of the macro size
    ram: entity work.mem_macro_sim
        generic map (
            AddressBits => 11,
            Writable    => true
        )
        port map (
            Q    => Q,
            CLK  => CLK,
            CEN  => CEN,
            WEN  => WEN,
            A    => A,
            D    => D,
            GWEN => GWEN,
            PGEN => PGEN
        );
end behavioural;