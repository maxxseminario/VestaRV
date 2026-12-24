-- Write-one-to-clear status flags: events from clk, clears and flags in ClkMem. An event that meets a clear wins, and
-- one event sets its flag once. With clk slower than ClkMem every event sets its flag within the synchronizer delay, if
-- the events of a flag are at least 4 - COUNT clk edges apart. With a faster clk, events merge while their flag is not
-- yet visible, and an event that finds 2 * COUNT - 1 others unconfirmed waits for a later clk edge: that is the only
-- case in which a clk that stops makes a flag late.

library ieee;
use ieee.std_logic_1164.all;

entity w1c_flags is
    generic (
        WIDTH : positive;
        COUNT : positive range 2 to 3 := 3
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
begin
    -- One circuit per flag
    bits: for i in 0 to WIDTH - 1 generate
        -- Event counts on both sides, and the flag state
        signal sent      : std_logic_vector(COUNT - 1 downto 0);
        signal sent_next : std_logic_vector(COUNT - 1 downto 0);
        signal got       : std_logic_vector(COUNT - 1 downto 0);
        signal got_d     : std_logic_vector(COUNT - 1 downto 0);
        signal back      : std_logic_vector(COUNT - 1 downto 0);
        signal pend      : std_logic;
        signal news      : std_logic;
        signal held      : std_logic;
    begin
        -- === Event side ===
        -- Johnson counter: one bit changes per event, and it repeats after 2 * COUNT events.
        sent_next <= sent(COUNT - 2 downto 0) & not sent(COUNT - 1);

        -- Counts the events, and holds one while there is no room
        send_proc: process(clk, resetn)
        begin
            if resetn = '0' then
                sent <= (others => '0');
                pend <= '0';
            elsif rising_edge(clk) then
                if sent_next = back then
                    pend <= pend or evt(i);
                else
                    pend <= '0';
                    if evt(i) = '1' or pend = '1' then
                        sent <= sent_next;
                    end if;
                end if;
            end if;
        end process;

        -- === Clock crossings ===
        -- Event count into ClkMem
        u_sync_sent: entity work.sync
            generic map (WIDTH => COUNT)
            port map (
                clk    => ClkMem,
                areset => resetn,
                d      => sent,
                q      => got
            );

        -- got may skip counts. A mix of its old and new bits lasts one edge and lets at most one event through, for
        -- which a skip has made room.
        u_sync_got: entity work.sync
            generic map (WIDTH => COUNT)
            port map (
                clk    => clk,
                areset => resetn,
                d      => got,
                q      => back
            );

        -- === Flag side ===
        -- Holds the flag until it is cleared
        flag_proc: process(ClkMem, resetn)
        begin
            if resetn = '0' then
                got_d <= (others => '0');
                held  <= '0';
            elsif rising_edge(ClkMem) then
                got_d <= got;
                held  <= news or (held and not clr(i));
            end if;
        end process;

        -- Not registered, so that a flag is as fast as a level through a two-stage synchronizer.
        news     <= '1' when got /= got_d else '0';
        new_q(i) <= news;
        flags(i) <= held or news;
    end generate;
end architecture;
