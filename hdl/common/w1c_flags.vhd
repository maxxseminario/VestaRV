-- Write-one-to-clear status flags: events from clk, clears and flags in ClkMem. An event that meets a clear wins, and one
-- event sets its flag once. The clocks may have any ratio, and clk may stop right after an event.

library ieee;
use ieee.std_logic_1164.all;

entity w1c_flags is
    generic (
        WIDTH : positive
    );
    port (
        clk    : in  std_logic;
        ClkMem : in  std_logic;
        resetn : in  std_logic;
        evt    : in  std_logic_vector(WIDTH - 1 downto 0);  -- high for one clk cycle per event
        clr    : in  std_logic_vector(WIDTH - 1 downto 0);  -- high in the ClkMem cycle of the clear
        new_q  : out std_logic_vector(WIDTH - 1 downto 0);  -- first ClkMem cycle of each event
        flags  : out std_logic_vector(WIDTH - 1 downto 0)
    );
end entity;

architecture rtl of w1c_flags is
    signal sent, sent_q, seen, seen_q : std_logic_vector(WIDTH - 1 downto 0);
    signal pend, news, held           : std_logic_vector(WIDTH - 1 downto 0);
begin
    -- sent toggles once per event that crosses. Events that come before ClkMem has seen the last toggle wait in pend.
    send_proc: process(clk, resetn)
    begin
        if resetn = '0' then
            sent <= (others => '0');
            pend <= (others => '0');
        elsif rising_edge(clk) then
            for i in evt'range loop
                if sent(i) = seen_q(i) then
                    sent(i) <= sent(i) xor (evt(i) or pend(i));
                    pend(i) <= '0';
                else
                    pend(i) <= pend(i) or evt(i);
                end if;
            end loop;
        end if;
    end process;

    u_sync_sent: entity work.sync
        generic map (WIDTH => WIDTH)
        port map (clk => ClkMem, areset => resetn, d => sent, q => sent_q);

    u_sync_seen: entity work.sync
        generic map (WIDTH => WIDTH)
        port map (clk => clk, areset => resetn, d => seen, q => seen_q);

    flag_proc: process(ClkMem, resetn)
    begin
        if resetn = '0' then
            seen <= (others => '0');
            held <= (others => '0');
        elsif rising_edge(ClkMem) then
            seen <= sent_q;
            held <= news or (held and not clr);
        end if;
    end process;

    -- Not registered, so that a flag is as fast as a level through a two-stage synchronizer.
    news  <= sent_q xor seen;
    new_q <= news;
    flags <= held or news;
end architecture;
