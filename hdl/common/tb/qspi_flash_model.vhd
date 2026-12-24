-- VestaRV: model of a QSPI flash
-- Follows the lanes and edge counts that the bench sets, and decodes no commands
-- Drives the lines only in the data phase of a read

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.qspi_bfm_pkg.all;

entity QSPI_flash_model is
    port (
        -- Pins of the QSPI; chip select is active low
        cs   : in std_logic;
        sck  : in std_logic;
        cpol : in std_logic;
        cpha : in std_logic;

        -- Shared data lines, and the drive of this model where io_oe is high
        io_in  : in  std_logic_vector(3 downto 0);
        io_out : out std_logic_vector(3 downto 0) := (others => '0');
        io_oe  : out std_logic_vector(3 downto 0) := (others => '0');

        -- Shape of the next transaction; a count of 0 leaves the phase out
        cfg_cmd_lanes   : in natural range 1 to 4 := 1;
        cfg_cmd_edges   : in natural := 8;
        cfg_addr_lanes  : in natural range 1 to 4 := 1;
        cfg_addr_edges  : in natural := 0;
        cfg_dummy_edges : in natural := 0;
        cfg_data_lanes  : in natural range 1 to 4 := 1;
        cfg_data_edges  : in natural := 0;
        cfg_dir_read    : in boolean := false;
        cfg_read_seed   : in std_logic_vector(7 downto 0) := x"A5";

        -- What was seen, valid from the end of a transaction to the next one
        obs_valid     : out std_logic := '0';
        obs_cmd       : out std_logic_vector(7 downto 0)  := (others => '0');
        obs_addr      : out std_logic_vector(31 downto 0) := (others => '0');
        obs_wdata     : out std_logic_vector(31 downto 0) := (others => '0');
        obs_txn_count : out natural := 0
    );
end entity QSPI_flash_model;

architecture behavioral of QSPI_flash_model is

    -- === Pin drive helpers ===
    -- Lines driven in a read; a single lane uses line 1
    function drive_oe_mask(lanes : natural) return std_logic_vector is
    begin
        case lanes is
            when 1      => return "0010";
            when 2      => return "0011";
            when others => return "1111";
        end case;
    end function;

    -- Places the next bits of a word on the active lanes
    function drive_nibble(
        word       : std_logic_vector(31 downto 0);
        nibble_idx : natural;
        lanes      : natural)
        return std_logic_vector is
        variable hi : integer;
        variable v  : std_logic_vector(3 downto 0) := "0000";
    begin
        hi := 31 - nibble_idx * lanes;
        if hi < 0 then
            -- Zeros past the end of the word
            return v;
        end if;
        case lanes is
            when 1 =>
                v(1) := word(hi);
            when 2 =>
                v(1) := word(hi);
                v(0) := word(hi - 1);
            when others =>
                v(3) := word(hi);
                v(2) := word(hi - 1);
                v(1) := word(hi - 2);
                v(0) := word(hi - 3);
        end case;
        return v;
    end function;

begin

    -- === Flash responder ===
    -- Follows chip select and walks through the phases at each clock edge
    resp : process (cs, sck)
        -- Sample edges so far, and the edge at which each phase ends
        variable phase_edge  : natural := 0;
        variable b1          : natural := 0;
        variable b2          : natural := 0;
        variable b3          : natural := 0;
        variable b4          : natural := 0;
        variable shift_cmd   : std_logic_vector(7 downto 0)  := (others => '0');
        variable shift_addr  : std_logic_vector(31 downto 0) := (others => '0');
        variable shift_wdata : std_logic_vector(31 downto 0) := (others => '0');
        variable tx_word     : std_logic_vector(31 downto 0) := (others => '0');
        variable txn_count   : natural := 0;
        variable leading     : boolean;
        variable samp        : boolean;
    begin
        if cs'event and cs = '0' then
            -- Start of a transaction
            phase_edge  := 0;
            shift_cmd   := (others => '0');
            shift_addr  := (others => '0');
            shift_wdata := (others => '0');
            tx_word     := (others => '0');
            b1 := cfg_cmd_edges;
            b2 := b1 + cfg_addr_edges;
            b3 := b2 + cfg_dummy_edges;
            b4 := b3 + cfg_data_edges;
            io_oe     <= (others => '0');
            io_out    <= (others => '0');
            obs_valid <= '0';

        elsif cs'event and cs = '1' then
            -- End of a transaction: show the results and release the lines
            io_oe         <= (others => '0');
            io_out        <= (others => '0');
            obs_cmd       <= shift_cmd;
            obs_addr      <= shift_addr;
            obs_wdata     <= shift_wdata;
            txn_count     := txn_count + 1;
            obs_txn_count <= txn_count;
            obs_valid     <= '1';

        elsif cs = '0' and sck'event then
            leading := (cpol = '0' and sck = '1') or (cpol = '1' and sck = '0');
            samp    := (cpha = '0' and leading) or (cpha = '1' and not leading);

            if samp then
                -- Sample edge: capture the command, address and write data
                if phase_edge < b1 then
                    for k in cfg_cmd_lanes - 1 downto 0 loop
                        shift_cmd := shift_cmd(6 downto 0) & io_in(k);
                    end loop;

                elsif phase_edge < b2 then
                    for k in cfg_addr_lanes - 1 downto 0 loop
                        shift_addr := shift_addr(30 downto 0) & io_in(k);
                    end loop;

                elsif phase_edge < b3 then
                    null;

                elsif phase_edge < b4 then
                    if not cfg_dir_read then
                        for k in cfg_data_lanes - 1 downto 0 loop
                            shift_wdata := shift_wdata(30 downto 0) & io_in(k);
                        end loop;
                    end if;
                end if;
                phase_edge := phase_edge + 1;

            else
                -- Drive edge: set up read data for the next sample edge
                if cfg_dir_read and phase_edge >= b3 and phase_edge < b4 then
                    if phase_edge = b3 then
                        -- The read data follows from the address and the seed
                        tx_word := qspi_read_pattern(shift_addr, cfg_read_seed);
                    end if;
                    io_oe  <= drive_oe_mask(cfg_data_lanes);
                    io_out <= drive_nibble(tx_word, phase_edge - b3, cfg_data_lanes);
                else
                    -- Released outside the data phase
                    io_oe  <= (others => '0');
                    io_out <= (others => '0');
                end if;
            end if;
        end if;
    end process resp;

end architecture behavioral;