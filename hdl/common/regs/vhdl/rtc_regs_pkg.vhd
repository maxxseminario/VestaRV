-- Real-Time Clock.
-- Generated from hdl/common/regs/rdl/rtc.rdl by rdl_vhdl_pkg.py. Do not edit.
-- _WORD is a word offset, _ADDR a byte offset, _IMPL the bits held in a software-written flop.

library ieee;
use ieee.std_logic_1164.all;
library work;
use work.constants.all;

package rtc_regs_pkg is

    -- === Registers ===
    -- RTC control register
    constant RTCxCR_WORD              : natural := 0;
    constant RTCxCR_ADDR              : natural := 0;
    constant RTCxCR_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant RTCxCR_IMPL              : std_logic_vector(31 downto 0) := "00000000000000000000000000011111";
    constant RTCTICKIE_MSB            : natural := 4;
    constant RTCTICKIE_LSB            : natural := 4;
    constant RTCTICKIE_RESET          : std_logic_vector(0 downto 0) := "0";
    constant RTCALMIE_MSB             : natural := 3;
    constant RTCALMIE_LSB             : natural := 3;
    constant RTCALMIE_RESET           : std_logic_vector(0 downto 0) := "0";
    constant RTCTICKEN_MSB            : natural := 2;
    constant RTCTICKEN_LSB            : natural := 2;
    constant RTCTICKEN_RESET          : std_logic_vector(0 downto 0) := "0";
    constant RTCALMEN_MSB             : natural := 1;
    constant RTCALMEN_LSB             : natural := 1;
    constant RTCALMEN_RESET           : std_logic_vector(0 downto 0) := "0";
    constant RTCEN_MSB                : natural := 0;
    constant RTCEN_LSB                : natural := 0;
    constant RTCEN_RESET              : std_logic_vector(0 downto 0) := "0";

    -- Wall-clock seconds
    constant RTCxSEC_WORD             : natural := 1;
    constant RTCxSEC_ADDR             : natural := 4;
    constant RTCxSEC_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant RTCxSEC_IMPL             : std_logic_vector(31 downto 0) := "11111111111111111111111111111111";
    constant RTCSEC_MSB               : natural := 31;
    constant RTCSEC_LSB               : natural := 0;
    constant RTCSEC_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";

    -- Subsecond prescaler
    constant RTCxSUB_WORD             : natural := 2;
    constant RTCxSUB_ADDR             : natural := 8;
    constant RTCxSUB_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant RTCxSUB_IMPL             : std_logic_vector(31 downto 0) := "00000000000000000111111111111111";
    constant RTCSUB_MSB               : natural := 14;
    constant RTCSUB_LSB               : natural := 0;
    constant RTCSUB_RESET             : std_logic_vector(14 downto 0) := "000000000000000";

    -- Alarm compare value, in seconds
    constant RTCxALM_WORD             : natural := 3;
    constant RTCxALM_ADDR             : natural := 12;
    constant RTCxALM_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant RTCxALM_IMPL             : std_logic_vector(31 downto 0) := "11111111111111111111111111111111";
    constant RTCALM_MSB               : natural := 31;
    constant RTCALM_LSB               : natural := 0;
    constant RTCALM_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";

    -- Periodic-tick reload, in subsecond ticks
    constant RTCxPER_WORD             : natural := 4;
    constant RTCxPER_ADDR             : natural := 16;
    constant RTCxPER_RESET            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant RTCxPER_IMPL             : std_logic_vector(31 downto 0) := "00000000000000001111111111111111";
    constant RTCPER_MSB               : natural := 15;
    constant RTCPER_LSB               : natural := 0;
    constant RTCPER_RESET             : std_logic_vector(15 downto 0) := "0000000000000000";

    -- RTC status register
    constant RTCxSR_WORD              : natural := 5;
    constant RTCxSR_ADDR              : natural := 20;
    constant RTCxSR_RESET             : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant RTCxSR_IMPL              : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant RTCTICKF_MSB             : natural := 2;
    constant RTCTICKF_LSB             : natural := 2;
    constant RTCTICKF_RESET           : std_logic_vector(0 downto 0) := "0";
    constant RTCALMF_MSB              : natural := 1;
    constant RTCALMF_LSB              : natural := 1;
    constant RTCALMF_RESET            : std_logic_vector(0 downto 0) := "0";
    constant RTCSYNC_MSB              : natural := 0;
    constant RTCSYNC_LSB              : natural := 0;
    constant RTCSYNC_RESET            : std_logic_vector(0 downto 0) := "0";

    -- Reserved for digital fractional-prescaler / ppm calibration
    constant RTCxTRIM_WORD            : natural := 6;
    constant RTCxTRIM_ADDR            : natural := 24;
    constant RTCxTRIM_RESET           : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";
    constant RTCxTRIM_IMPL            : std_logic_vector(31 downto 0) := "00000000000000000000000000000000";

    -- === Decoded names ===
    -- Word offsets under the names RTC.vhd decodes
    constant SLOT_CR                  : natural := 0;
    constant SLOT_SEC                 : natural := 1;
    constant SLOT_SUB                 : natural := 2;
    constant SLOT_ALM                 : natural := 3;
    constant SLOT_PER                 : natural := 4;
    constant SLOT_SR                  : natural := 5;
    constant SLOT_TRIM                : natural := 6;

    -- === Register tables ===
    -- periph_regs tables, one row per word; a _reserved_ row has no register
    constant NWORDS                   : natural := 7;
    subtype  reg_arr_t is word_array(0 to NWORDS-1);

    -- Reset values
    constant RSTVAL   : reg_arr_t := (
        x"00000000",  -- RTCxCR
        x"00000000",  -- RTCxSEC
        x"00000000",  -- RTCxSUB
        x"00000000",  -- RTCxALM
        x"00000000",  -- RTCxPER
        x"00000000",  -- RTCxSR
        x"00000000"   -- RTCxTRIM
    );

    -- Bits that software writes and a flop holds
    constant IMPL     : reg_arr_t := (
        x"0000001F",  -- RTCxCR
        x"FFFFFFFF",  -- RTCxSEC
        x"00007FFF",  -- RTCxSUB
        x"FFFFFFFF",  -- RTCxALM
        x"0000FFFF",  -- RTCxPER
        x"00000000",  -- RTCxSR
        x"00000000"   -- RTCxTRIM
    );

    -- Bits with a side effect when written or read
    constant W1C      : reg_arr_t := (
        RTCxSR_WORD => x"00000006",
        others      => (others => '0')
    );
    constant WOSET    : reg_arr_t := (others => (others => '0'));
    constant WOT      : reg_arr_t := (others => (others => '0'));
    constant PULSE    : reg_arr_t := (others => (others => '0'));
    constant RCLR     : reg_arr_t := (others => (others => '0'));

    -- Bits that hardware drives
    constant HWOWN    : reg_arr_t := (
        RTCxSEC_WORD => x"FFFFFFFF",
        RTCxSUB_WORD => x"00007FFF",
        RTCxSR_WORD  => x"00000007",
        others       => (others => '0')
    );

end package rtc_regs_pkg;
