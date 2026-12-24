-- VestaRV: carries the NFC tag state from one clock to another
-- The state is a binary code, so it crosses as a held word with a request and an acknowledge toggle.

library ieee;
use ieee.std_logic_1164.all;

entity nfc_state_sync is
    port (
        resetn    : in  std_logic;

        -- Sending side
        src_clk   : in  std_logic;
        src_state : in  std_logic_vector(3 downto 0);

        -- Receiving side
        dst_clk   : in  std_logic;
        dst_state : out std_logic_vector(3 downto 0)
    );
end entity nfc_state_sync;

architecture rtl of nfc_state_sync is

    -- Held state and its handshake
    signal state_cap      : std_logic_vector(3 downto 0);
    signal state_req      : std_logic;
    signal state_ack      : std_logic;
    signal state_req_prev : std_logic;
    signal state_req_q    : std_logic_vector(0 downto 0);
    signal state_ack_q    : std_logic_vector(0 downto 0);

begin

    -- Request to the receiving clock, acknowledge back to the sending clock
    u_sync_state_req : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => dst_clk,
            areset => resetn,
            d(0)   => state_req,
            q      => state_req_q
        );

    u_sync_state_ack : entity work.sync
        generic map (
            WIDTH => 1,
            DEPTH => 2
        )
        port map (
            clk    => src_clk,
            areset => resetn,
            d(0)   => state_ack,
            q      => state_ack_q
        );

    -- Sends each new state once the last one has arrived
    send_proc: process(src_clk, resetn)
    begin
        if resetn = '0' then
            state_cap <= (others => '0');
            state_req <= '0';
        elsif rising_edge(src_clk) then
            if state_req = state_ack_q(0) and src_state /= state_cap then
                state_cap <= src_state;
                state_req <= not state_req;
            end if;
        end if;
    end process;

    -- Takes the held state on each request
    receive_proc: process(dst_clk, resetn)
    begin
        if resetn = '0' then
            dst_state      <= (others => '0');
            state_req_prev <= '0';
            state_ack      <= '0';
        elsif rising_edge(dst_clk) then
            state_req_prev <= state_req_q(0);
            if state_req_q(0) /= state_req_prev then
                dst_state <= state_cap;
                state_ack <= not state_ack;
            end if;
        end if;
    end process;

end architecture rtl;
