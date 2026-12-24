-- VestaRV: ST25DV dynamic tag model
-- Models the I2C side of the NFC tag: EEPROM, mailbox, energy harvesting and GPO
-- RF is only a set of bench inputs, and I2C timing is not checked

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity st25dv_model is
    generic (
        -- EEPROM write time for one row
        T_W        : time := 5 ms;

        -- Device identity; the revision is a placeholder
        IC_REF_VAL : std_logic_vector(7 downto 0) := x"51";
        IC_REV_VAL : std_logic_vector(7 downto 0) := x"01"
    );
    port (
        -- Power
        resetn : in std_logic := '1';
        vcc_on : in std_logic := '1';

        -- I2C slave, open drain: sda_oe pulls the line low
        scl     : in  std_logic;
        sda_in  : in  std_logic;
        sda_out : out std_logic := '0';
        sda_oe  : out std_logic := '0';

        -- GPO, open drain: gpo_oe pulls the line low
        gpo_out : out std_logic := '0';
        gpo_oe  : out std_logic := '0';

        -- Energy harvesting: enabled, delivering, and the current set by the bench
        eh_enabled   : out std_logic := '0';
        veh_active   : out std_logic := '0';
        veh_avail_ua : out natural   := 0;
        cfg_veh_ua   : in  natural   := 0;

        -- RF side: field level, and events for a message put, a message read and a write
        rf_field    : in std_logic := '0';
        rf_put_msg  : in std_logic := '0';
        rf_put_len  : in natural   := 0;
        rf_put_seed : in std_logic_vector(7 downto 0) := x"00";
        rf_get_msg  : in std_logic := '0';
        rf_write_ee : in std_logic := '0';

        -- Observations
        obs_devsel      : out std_logic_vector(7 downto 0) := (others => '0');
        obs_addr        : out natural   := 0;
        obs_txn_count   : out natural   := 0;
        obs_wcommit     : out natural   := 0;
        obs_devsel_nack : out natural   := 0;
        obs_busy        : out std_logic := '0';
        obs_it_sts      : out std_logic_vector(7 downto 0) := (others => '0');
        obs_mb_ctrl     : out std_logic_vector(7 downto 0) := (others => '0');
        obs_mb_len      : out std_logic_vector(7 downto 0) := (others => '0');
        obs_i2c_sso     : out std_logic := '0';
        obs_rf_off      : out std_logic := '0'
    );
end entity st25dv_model;

architecture behavioral of st25dv_model is

    -- === Types and constants ===
    -- Byte memory
    type byte_mem_t is array (natural range <>) of std_logic_vector(7 downto 0);

    -- Address map
    constant A_USER_TOP : natural := 16#1FFF#;
    constant A_DYN_LO   : natural := 16#2000#;
    constant A_DYN_HI   : natural := 16#2007#;
    constant A_MB_LO    : natural := 16#2008#;
    constant A_MB_HI    : natural := 16#2107#;
    constant A_SYS_TOP  : natural := 16#0023#;
    constant A_SYS_RO   : natural := 16#0010#;
    constant A_PWD      : natural := 16#0900#;

begin

    -- Open drain: never driven high
    sda_out <= '0';
    gpo_out <= '0';

    -- === Tag behavior ===
    -- The whole device in one process
    dev : process (
        scl,
        sda_in,
        resetn,
        vcc_on,
        rf_field,
        rf_put_msg,
        rf_get_msg,
        rf_write_ee,
        cfg_veh_ua)

        -- EEPROM contents and password, kept through reset
        variable umem : byte_mem_t(0 to 8191) := (others => x"00");
        variable pwd  : byte_mem_t(0 to 7)    := (others => x"00");

        -- System registers at their factory values
        variable sysr : byte_mem_t(0 to 35) := (
            16#00# => x"11",
            16#01# => x"0C",
            16#02# => x"01",
            -- I2C setup and memory size
            16#0E# => x"1A",
            16#14# => x"FF",
            16#15# => x"07",
            16#16# => x"03",
            -- Device identity and serial number
            16#17# => IC_REF_VAL,
            16#18# => x"11",
            16#19# => x"22",
            16#1A# => x"33",
            16#1B# => x"44",
            16#1C# => x"55",
            16#1D# => x"51",
            16#1E# => x"02",
            16#1F# => x"E0",
            16#20# => IC_REV_VAL,
            others => x"00"
        );

        -- Dynamic registers and mailbox, lost at reset
        variable mbox        : byte_mem_t(0 to 255) := (others => x"00");
        variable gpo_dyn_en  : std_logic := '1';
        variable eh_en       : std_logic := '0';
        variable rf_mngt_dyn : std_logic_vector(7 downto 0) := (others => '0');
        variable sso         : std_logic := '0';
        variable it_sts      : std_logic_vector(7 downto 0) := (others => '0');
        variable mb_ctrl     : std_logic_vector(7 downto 0) := (others => '0');
        variable mb_len      : std_logic_vector(7 downto 0) := (others => '0');
        variable rf_off_v    : std_logic := '0';

        -- I2C frame state
        variable active    : boolean := false;
        variable edge      : natural := 0;
        variable shift     : std_logic_vector(7 downto 0) := (others => '0');
        variable dev_ok    : boolean := false;
        variable rfsw      : boolean := false;
        variable is_read   : boolean := false;
        variable e2v       : std_logic := '0';
        variable base_hi   : std_logic_vector(7 downto 0) := (others => '0');
        variable base_addr : natural := 0;
        variable addr_ctr  : natural := 0;
        variable wcnt      : natural := 0;
        variable wbuf      : byte_mem_t(0 to 255) := (others => x"00");

        -- One refused byte cancels the whole write
        variable dead      : boolean := false;
        variable rbyte     : std_logic_vector(7 downto 0) := (others => '0');
        variable rd_dead   : boolean := false;
        variable mb_end_rd : boolean := false;

        -- End of the internal write cycle
        variable busy_to   : time    := 0 ns;

        variable txn_v     : natural := 0;
        variable wcommit_v : natural := 0;
        variable dsnack_v  : natural := 0;

        -- Working variables
        variable g     : natural;
        variable bp    : natural;
        variable kk    : natural;
        variable k     : natural;
        variable ackit : boolean;
        variable okv   : boolean;

        -- Pulse width set by the GPO2 register
        impure function gpo_pulse_len return time is
        begin
            return 301 us - to_integer(unsigned(sysr(16#01#)(4 downto 2))) * 37650 ns;
        end function;

        -- Send a pulse when the source and the output are enabled
        procedure gpo_pulse(src_en : in std_logic) is
        begin
            if src_en = '1' and gpo_dyn_en = '1' then
                gpo_oe <= '1', '0' after gpo_pulse_len;
            end if;
        end procedure;

        -- Read one byte; a failed read gives all ones and stops the address counter
        procedure rd_fetch(
            a  : in  natural;
            e2 : in  std_logic;
            d  : out std_logic_vector(7 downto 0);
            ok : out boolean) is
        begin
            d  := x"FF";
            ok := false;
            if e2 = '1' then
                if a <= A_SYS_TOP then
                    d := sysr(a);
                    ok := true;
                elsif a >= A_PWD and a <= A_PWD + 7 then
                    -- The password can be read only with the session open
                    if sso = '1' then
                        d := pwd(a - A_PWD);
                        ok := true;
                    end if;
                end if;
            else
                -- User memory
                if a <= A_USER_TOP then
                    d := umem(a);
                    ok := true;

                -- Dynamic registers
                elsif a = 16#2000# then
                    d := "0000000" & gpo_dyn_en;
                    ok := true;
                elsif a = 16#2001# then
                    d := x"00";
                    ok := true;
                elsif a = 16#2002# then
                    d := "0000" & to_X01(vcc_on) & to_X01(rf_field) & eh_en & eh_en;
                    ok := true;
                elsif a = 16#2003# then
                    d := rf_mngt_dyn;
                    ok := true;
                elsif a = 16#2004# then
                    d := "0000000" & sso;
                    ok := true;
                elsif a = 16#2005# then
                    d := it_sts;
                    ok := true;
                elsif a = 16#2006# then
                    d := mb_ctrl;
                    ok := true;
                elsif a = 16#2007# then
                    d := mb_len;
                    ok := true;

                -- Mailbox, all ones past the end of the message
                elsif a >= A_MB_LO and a <= A_MB_HI then
                    if mb_ctrl(0) = '1' then
                        ok := true;
                        if (a - A_MB_LO) <= to_integer(unsigned(mb_len)) then
                            d := mbox(a - A_MB_LO);
                        else
                            d := x"FF";
                        end if;
                    end if;
                end if;
            end if;
        end procedure;

        -- Decide whether a data byte is acknowledged
        procedure wr_allowed(
            k  : in  natural;
            ok : out boolean) is
            variable aa : natural;
        begin
            ok := false;
            aa := base_addr + k;
            if e2v = '1' then
                if base_addr = A_PWD then
                    -- Password command, refused while the mailbox is on
                    if mb_ctrl(0) = '1' then
                        ok := false;
                    elsif k < 17 then
                        ok := true;
                    end if;

                -- System registers: one byte, session open, writable address
                elsif base_addr <= A_SYS_TOP then
                    if k > 0 then                 ok := false;
                    elsif sso = '0' then          ok := false;
                    elsif base_addr >= A_SYS_RO then ok := false;
                    else                          ok := true;
                    end if;
                end if;
            else
                -- User memory: refused while the mailbox is on, never past the end
                if base_addr <= A_USER_TOP then
                    if mb_ctrl(0) = '1' then      ok := false;
                    elsif k >= 256 then           ok := false;
                    elsif aa > A_USER_TOP then    ok := false;
                    else                          ok := true;
                    end if;

                -- Dynamic registers: one byte, writable address
                elsif base_addr >= A_DYN_LO and base_addr <= A_DYN_HI then
                    if k > 0 then                 ok := false;
                    elsif base_addr = 16#2001# or base_addr = 16#2004# or
                          base_addr = 16#2005# or base_addr = 16#2007# then
                        ok := false;
                    else                          ok := true;
                    end if;

                -- Mailbox: must be on, free and large enough
                elsif base_addr = A_MB_LO then
                    if mb_ctrl(0) = '0' then      ok := false;
                    elsif mb_ctrl(1) = '1' or mb_ctrl(2) = '1' then
                        ok := false;
                    elsif aa > A_MB_HI then       ok := false;
                    else                          ok := true;
                    end if;
                end if;

                -- A mailbox write to any other start address is refused
            end if;
        end procedure;

        -- Store the accepted bytes at the STOP
        procedure commit_write is
            variable n    : natural;
            variable r0   : natural;
            variable r1   : natural;
            variable rows : natural;
            variable wt   : time;
            variable code : std_logic_vector(7 downto 0);
            variable same : boolean;
        begin
            n := wcnt;
            if dead or n = 0 then
                return;
            end if;

            wt := 0 ns;

            if e2v = '1' and base_addr = A_PWD then
                -- Password command: both copies must match
                if n = 17 then
                    code := wbuf(8);
                    same := true;
                    for j in 0 to 7 loop
                        if wbuf(j) /= wbuf(9 + j) then same := false; end if;
                    end loop;
                    if same then
                        -- Present a password
                        if code = x"09" then
                            sso := '1';
                            for j in 0 to 7 loop
                                if wbuf(j) /= pwd(j) then sso := '0'; end if;
                            end loop;

                        -- Change the password
                        elsif code = x"07" then
                            if sso = '1' then
                                for j in 0 to 7 loop pwd(j) := wbuf(j); end loop;
                                wt := T_W;
                            end if;
                        end if;
                    end if;
                end if;

            elsif e2v = '1' then
                -- System register
                sysr(base_addr) := wbuf(0);
                wt := T_W;

                -- Settings that also change a dynamic register
                if base_addr = 16#00# then
                    gpo_dyn_en := wbuf(0)(0);
                elsif base_addr = 16#02# then
                    if wbuf(0)(0) = '0' then eh_en := '1'; end if;
                elsif base_addr = 16#0D# then
                    if wbuf(0)(0) = '0' then mb_ctrl(0) := '0'; end if;
                end if;

            elsif base_addr <= A_USER_TOP then
                -- User memory, with a write time for each row
                for j in 0 to n - 1 loop
                    umem(base_addr + j) := wbuf(j);
                end loop;
                r0   := base_addr / 16;
                r1   := (base_addr + n - 1) / 16;
                rows := r1 - r0 + 1;
                wt   := rows * T_W;

            elsif base_addr >= A_DYN_LO and base_addr <= A_DYN_HI then
                -- Dynamic registers, written at once
                if base_addr = 16#2000# then
                    gpo_dyn_en := wbuf(0)(0);
                elsif base_addr = 16#2002# then
                    eh_en := wbuf(0)(0);
                elsif base_addr = 16#2003# then
                    rf_mngt_dyn := wbuf(0);
                elsif base_addr = 16#2006# then
                    -- The mailbox can be enabled only if the system setting allows it
                    mb_ctrl(0) := wbuf(0)(0) and sysr(16#0D#)(0);
                    if mb_ctrl(0) = '0' then
                        mb_ctrl(7 downto 1) := (others => '0');
                        mb_len := (others => '0');
                    end if;
                end if;

            elsif base_addr = A_MB_LO then
                -- Mailbox message, written at once
                for j in 0 to n - 1 loop
                    mbox(j) := wbuf(j);
                end loop;
                mb_len     := std_logic_vector(to_unsigned(n - 1, 8));
                mb_ctrl(1) := '1';
                mb_ctrl(6) := '1';
                mb_ctrl(7) := '0';
            end if;

            wcommit_v := wcommit_v + 1;

            if wt > 0 ns then
                busy_to  := now + wt;
                obs_busy <= '1', '0' after wt;

                -- The write interrupt comes at the end of the write cycle
                if sysr(16#01#)(0) = '1' and gpo_dyn_en = '1' then
                    gpo_oe <= '0', '1' after wt, '0' after wt + gpo_pulse_len;
                end if;
            end if;
        end procedure;

        -- Restart: load the dynamic registers and drop the I2C frame
        procedure do_boot is
        begin
            gpo_dyn_en  := sysr(16#00#)(0);
            eh_en       := not sysr(16#02#)(0);
            rf_mngt_dyn := sysr(16#03#);
            sso         := '0';
            it_sts      := (others => '0');
            mb_ctrl     := (others => '0');
            mb_len      := (others => '0');
            rf_off_v    := '0';
            active      := false;
            dev_ok      := false;
            rfsw        := false;
            is_read     := false;
            dead        := false;
            rd_dead     := false;
            mb_end_rd   := false;
            edge        := 0;
            wcnt        := 0;
            addr_ctr    := 0;
            base_addr   := 0;
            busy_to     := 0 ns;
            sda_oe      <= '0';
            gpo_oe      <= '0';
            obs_busy    <= '0';
        end procedure;

    begin
        -- Power-on reset
        if resetn'event and to_X01(resetn) = '1' then
            do_boot;
        end if;

        -- RF field change
        if rf_field'event then
            if to_X01(rf_field) = '1' then
                it_sts(4) := '1';
            else
                it_sts(3) := '1';
            end if;
            gpo_pulse(sysr(16#00#)(4));
        end if;

        if rf_put_msg'event and to_X01(rf_put_msg) = '1' then
            -- An RF reader leaves a message, if the mailbox is on and free
            if mb_ctrl(0) = '1' and mb_ctrl(1) = '0' and mb_ctrl(2) = '0'
               and rf_put_len > 0 and rf_put_len <= 256 then
                for i in 0 to rf_put_len - 1 loop
                    mbox(i) := std_logic_vector(unsigned(rf_put_seed) +
                                                to_unsigned(i mod 256, 8));
                end loop;
                mb_len     := std_logic_vector(to_unsigned(rf_put_len - 1, 8));
                mb_ctrl(2) := '1';
                mb_ctrl(7) := '1';
                mb_ctrl(6) := '0';
                it_sts(5)  := '1';
                gpo_pulse(sysr(16#00#)(5));
            end if;
        end if;

        if rf_get_msg'event and to_X01(rf_get_msg) = '1' then
            -- An RF reader takes the message
            if mb_ctrl(0) = '1' and mb_ctrl(1) = '1' then
                mb_ctrl(1) := '0';
                it_sts(6)  := '1';
                gpo_pulse(sysr(16#00#)(6));
            end if;
        end if;

        -- An RF reader wrote the EEPROM
        if rf_write_ee'event and to_X01(rf_write_ee) = '1' then
            it_sts(7) := '1';
            gpo_pulse(sysr(16#00#)(7));
        end if;

        -- === I2C protocol ===
        -- Counts clock edges in groups of nine: eight data bits and the acknowledge
        if sda_in'event and to_X01(scl) = '1' then
            if to_X01(sda_in) = '0' then
                -- START, which keeps the address counter so that random reads work
                edge      := 0;
                shift     := (others => '0');
                dev_ok    := false;
                rfsw      := false;
                is_read   := false;
                dead      := false;
                rd_dead   := false;
                mb_end_rd := false;
                wcnt      := 0;
                active    := true;
                sda_oe    <= '0';
            else
                -- STOP
                if active then
                    if not is_read then
                        commit_write;
                    end if;
                    if mb_end_rd then
                        -- Reading the last message byte frees the mailbox
                        mb_ctrl(2) := '0';
                        mb_end_rd  := false;
                    end if;
                    txn_v := txn_v + 1;
                end if;
                active := false;
                sda_oe <= '0';
            end if;

        -- Rising clock edge: sample
        elsif active and scl'event and to_X01(scl) = '1' then
            g  := edge / 9;
            bp := edge mod 9;

            if bp < 8 then
                if g = 0 or (dev_ok and (not rfsw) and (not is_read)) then
                    shift := shift(6 downto 0) & to_X01(sda_in);
                end if;
            else
                if g = 0 then
                    null;
                elsif dev_ok and (not rfsw) and is_read then
                    -- A byte was sent: apply its read effects, then look at the acknowledge
                    if not rd_dead then
                        -- Reading the interrupt status clears it
                        if e2v = '0' and addr_ctr = 16#2005# then
                            it_sts := (others => '0');
                        end if;
                        if e2v = '0' and addr_ctr >= A_MB_LO and addr_ctr <= A_MB_HI
                           and mb_ctrl(0) = '1'
                           and (addr_ctr - A_MB_LO) = to_integer(unsigned(mb_len)) then
                            mb_end_rd := true;
                        end if;
                        addr_ctr := addr_ctr + 1;
                    end if;

                    -- No acknowledge means that this was the last byte
                    if to_X01(sda_in) = '1' then
                        rd_dead := true;
                    end if;
                end if;
            end if;

            edge := edge + 1;

        -- Falling clock edge: drive the next bit
        elsif active and scl'event and to_X01(scl) = '0' then
            g  := edge / 9;
            bp := edge mod 9;

            if g = 0 then
                if bp = 8 then
                    -- Device select, compared with the I2C setup register
                    obs_devsel <= shift;
                    is_read    := (shift(0) = '1');
                    e2v        := shift(3);
                    dev_ok     := false;
                    rfsw       := false;

                    -- No answer during a write cycle
                    if now < busy_to then
                        dev_ok := false;
                    elsif shift(7 downto 4) = sysr(16#0E#)(3 downto 0)
                          and shift(1) = sysr(16#0E#)(4) then
                        if shift(2) = '1' then
                            dev_ok := true;
                        elsif shift(0) = '0' and sysr(16#0E#)(5) = '1' then
                            -- RF switch command, which has no effect here except on an observation
                            dev_ok := true;
                            rfsw   := true;
                            if shift(3) = '0' then
                                rf_off_v := '1';
                                gpo_pulse(sysr(16#01#)(1));
                            else
                                rf_off_v := '0';
                            end if;
                        end if;
                    end if;

                    -- Acknowledge the device select
                    if dev_ok then
                        sda_oe <= '1';
                    else
                        sda_oe   <= '0';
                        dsnack_v := dsnack_v + 1;
                    end if;
                else
                    sda_oe <= '0';
                end if;

            elsif dev_ok and (not rfsw) and (not is_read) then
                -- Write frame: two address bytes, then data
                if bp = 8 then
                    kk    := g - 1;
                    ackit := false;
                    if kk = 0 then
                        base_hi := shift;
                        ackit   := true;
                    elsif kk = 1 then
                        base_addr := to_integer(unsigned(base_hi)) * 256 +
                                     to_integer(unsigned(shift));
                        addr_ctr  := base_addr;
                        obs_addr  <= base_addr;
                        ackit     := true;
                    else
                        k := kk - 2;
                        if dead then
                            ackit := false;
                        else
                            wr_allowed(k, ackit);
                            if ackit then
                                wbuf(k) := shift;
                                wcnt    := k + 1;
                            else
                                -- Refuse all later bytes too
                                dead := true;
                            end if;
                        end if;
                    end if;
                    if ackit then
                        sda_oe <= '1';
                    else
                        sda_oe <= '0';
                    end if;
                else
                    sda_oe <= '0';
                end if;

            elsif dev_ok and (not rfsw) and is_read then
                -- Read frame: send data bytes
                if bp = 0 then
                    if rd_dead then
                        rbyte := x"FF";
                    else
                        rd_fetch(addr_ctr, e2v, rbyte, okv);

                        -- A failed read gives all ones from here on
                        if not okv then
                            rd_dead := true;
                            rbyte   := x"FF";
                        end if;
                    end if;
                    obs_addr <= addr_ctr;
                end if;
                if bp < 8 then
                    if rbyte(7 - bp) = '0' then
                        sda_oe <= '1';
                    else
                        sda_oe <= '0';
                    end if;
                else
                    sda_oe <= '0';
                end if;

            else
                sda_oe <= '0';
            end if;
        end if;

        -- Publish the state
        obs_txn_count   <= txn_v;
        obs_wcommit     <= wcommit_v;
        obs_devsel_nack <= dsnack_v;
        obs_it_sts      <= it_sts;
        obs_mb_ctrl     <= mb_ctrl;
        obs_mb_len      <= mb_len;
        obs_i2c_sso     <= sso;
        obs_rf_off      <= rf_off_v;

        -- Energy harvesting output
        eh_enabled <= eh_en;
        if eh_en = '1' and to_X01(rf_field) = '1' then
            veh_active   <= '1';
            veh_avail_ua <= cfg_veh_ua;
        else
            veh_active   <= '0';
            veh_avail_ua <= 0;
        end if;
    end process dev;

end architecture behavioral;
