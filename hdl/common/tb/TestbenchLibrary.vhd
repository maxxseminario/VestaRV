-- VestaRV: testbench helper library
-- Memory access, clock waiting and UART traffic for test benches, for simulation only

library ieee;
use ieee.std_logic_1164.all;
use ieee.std_logic_arith.all;
use ieee.std_logic_unsigned.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
library work;
use work.Constants.all;

package TestbenchLibrary is

	-- Reads one memory word
	procedure ReadMemory
	(
		constant WordAddress: in	natural;
		variable rdata_out	: out	word;
		signal	Clk			: in	sl;
		signal	MAB			: out	word;
		signal	rdata		: in	word;
		signal	ClkMem		: out	sl;
		signal	EnMem		: out	sl;
		signal	WEn			: out	slv(3 downto 0)
	);

	-- Writes one memory word
	procedure WriteMemory
	(
		constant WordAddress: in	natural;
		constant wdata_in	: in	word;
		signal	Clk			: in	sl;
		signal	MAB			: out	word;
		signal	wdata		: out	word;
		signal	ClkMem		: out	sl;
		signal	EnMem		: out	sl;
		signal	WEn			: out	slv(3 downto 0)
	);

	-- Waits for a number of rising edges
	procedure WaitForRisingEdges
	(
		constant	Edges	: in	natural;
		signal		Clk		: in	sl
	);

	-- Receives one character from the UART output of the chip
	procedure UartReceiveCharFromTX
	(
		constant baudratePeriod	: in	time;
		signal TX				: in	sl;
		signal TXing			: out	sl;
		variable TXChar			: out	character
	);

	-- Sends one character to the UART input of the chip
	procedure UartSendCharToRX
	(
		constant baudratePeriod	: in	time;
		signal RX				: out	sl;
		signal RXing			: out	sl;
		variable RXChar			: in	character
	);

	-- Receives a fixed number of characters
	procedure UartReceiveStringFromTX
	(
		constant baudratePeriod	: in	time;
		constant NumChars		: in	natural;
		signal TX				: in	sl;
		signal TXing			: out	sl;
		variable TXStr			: out	string
	);

	-- Receives characters up to and including a given one
	procedure UartReceiveStringFromTXUntil
	(
		constant baudratePeriod	: in	time;
		constant UntilChar		: in	character;
		signal TX				: in	sl;
		signal TXing			: out	sl;
		variable TXStr			: out	string
	);

	-- Sends the first characters of a string
	procedure UartSendStrNToRX
	(
		constant baudratePeriod	: in	time;
		constant NumChars		: in	natural;
		signal RX				: out	sl;
		signal RXing			: out	sl;
		variable RXStr			: in	string
	);

	-- Sends a whole string
	procedure UartSendStrToRX
	(
		constant baudratePeriod	: in	time;
		signal RX				: out	sl;
		signal RXing			: out	sl;
		variable RXStr			: in	string
	);

end TestbenchLibrary;

package body TestbenchLibrary is

	-- === Memory access ===
	-- Reads one word; call it just after a rising edge, and it ends after a falling edge
	procedure ReadMemory
	(
		constant WordAddress: in	natural;
		variable rdata_out	: out	word;
		signal	Clk			: in	sl;
		signal	MAB			: out	word;
		signal	rdata		: in	word;
		signal	ClkMem		: out	sl;
		signal	EnMem		: out	sl;
		signal	WEn			: out	slv(3 downto 0)
	) is
	begin
		wait until Clk = '1';

		-- Set the address and enable the memory
		MAB(31 downto 2) <= int2slv(WordAddress, 30);
		MAB(1 downto 0) <= "00";
		WEn <= (others => mem_deassert);
		EnMem <= mem_assert;
		wait until rising_edge(Clk);

		-- Clock in the address
		ClkMem <= '1';
		wait until falling_edge(Clk);

		-- Read the result and disable the memory
		ClkMem <= '0';
		rdata_out := rdata;
		EnMem <= mem_deassert;

	end procedure;

	-- Writes one word, with the same timing as a read
	procedure WriteMemory
	(
		constant WordAddress: in	natural;
		constant wdata_in	: in	word;
		signal	Clk			: in	sl;
		signal	MAB			: out	word;
		signal	wdata		: out	word;
		signal	ClkMem		: out	sl;
		signal	EnMem		: out	sl;
		signal	WEn			: out	slv(3 downto 0)
	) is
	begin
		wait until Clk = '1';

		-- Set the address and data, and enable all byte lanes
		MAB(31 downto 2) <= int2slv(WordAddress, 30);
		MAB(1 downto 0) <= "00";
		wdata <= wdata_in;
		WEn <= (others => mem_assert);
		EnMem <= mem_assert;
		wait until rising_edge(Clk);

		-- Clock in the address and the data
		ClkMem <= '1';
		wait until falling_edge(Clk);

		-- Disable the memory
		ClkMem <= '0';
		EnMem <= mem_deassert;
		WEn <= (others => mem_deassert);

	end procedure;

	-- === Clock wait ===
	-- Waits for a number of rising edges
	procedure WaitForRisingEdges
	(
		constant	Edges	: in	natural;
		signal		Clk		: in	sl
	) is
	begin
		for i in 1 to Edges loop
			wait until rising_edge(Clk);
		end loop;
	end procedure;

	-- === UART ===
	-- Receives one character
	procedure UartReceiveCharFromTX
	(
		constant baudratePeriod	: in	time;
		signal TX				: in	sl;
		signal TXing			: out	sl;
		variable TXChar			: out	character
	) is
		variable tmp : slv(7 downto 0) := (others => '0');
	begin
		-- Wait for the start bit, then skip to the middle of bit 0
		wait until TX = '0';
		TXing <= '1';
		wait for 1.5 * baudratePeriod;

		-- Sample eight data bits, lowest first
		for i in 0 to 7 loop
			tmp := TX & tmp(7 downto 1);
			wait for baudratePeriod;
		end loop;
		TXChar := character'val(slv2uint(tmp));
		TXing <= '0';
	end procedure;

	-- Sends one character
	procedure UartSendCharToRX
	(
		constant baudratePeriod	: in	time;
		signal RX				: out	sl;
		signal RXing			: out	sl;
		variable RXChar			: in	character
	) is
		variable RXSLV : slv(7 downto 0);
	begin
		RXing <= '1';
		RXSLV := uint2slv(character'pos(RXChar), 8);

		-- Start bit
		RX <= '0';
		wait for baudratePeriod;

		-- Data, lowest bit first
		for i in 0 to 7 loop
			RX <= RXSLV(i);
			wait for baudratePeriod;
		end loop;

		-- Stop bit
		RX <= '1';
		wait for baudratePeriod;
		RXing <= '0';
	end procedure;

	-- Receives a fixed number of characters
	procedure UartReceiveStringFromTX
	(
		constant baudratePeriod	: in	time;
		constant NumChars		: in	natural;
		signal TX				: in	sl;
		signal TXing			: out	sl;
		variable TXStr			: out	string
	) is
		variable TXChar : character;
	begin
		for i in 1 to NumChars loop
			UartReceiveCharFromTX(baudratePeriod, TX, TXing, TXChar);
			TXStr(i) := TXChar;
		end loop;

		-- Fill the rest of the string with null characters
		for i in NumChars + 1 to TXStr'length loop
			TXStr(i) := nul;
		end loop;
	end procedure;

	-- Receives characters up to and including a given one
	procedure UartReceiveStringFromTXUntil
	(
		constant baudratePeriod	: in	time;
		constant UntilChar		: in	character;
		signal TX				: in	sl;
		signal TXing			: out	sl;
		variable TXStr			: out	string
	) is
		variable TXChar : character;
		variable i : integer;
	begin
		-- Start with any other character, so that the loop is entered
		TXChar := nul;
		if UntilChar = nul then
			TXChar := 'a';
		end if;

		i := 1;
		while TXChar /= UntilChar loop
			UartReceiveCharFromTX(baudratePeriod, TX, TXing, TXChar);
			TXStr(i) := TXChar;
			i := i + 1;
		end loop;

		-- Fill the rest of the string with null characters
		for j in i to TXStr'length loop
			TXStr(j) := nul;
		end loop;
	end procedure;

	-- Sends the first characters of a string
	procedure UartSendStrNToRX
	(
		constant baudratePeriod	: in	time;
		constant NumChars		: in	natural;
		signal RX				: out	sl;
		signal RXing			: out	sl;
		variable RXStr			: in	string
	) is
		variable RXChar : character;
	begin
		for i in 1 to NumChars loop
			RXChar := RXStr(i);
			UartSendCharToRX(baudratePeriod, RX, RXing, RXChar);
		end loop;
	end procedure;

	-- Sends a whole string
	procedure UartSendStrToRX
	(
		constant baudratePeriod	: in	time;
		signal RX				: out	sl;
		signal RXing			: out	sl;
		variable RXStr			: in	string
	) is
		variable RXChar : character;
	begin
		UartSendStrNToRX(baudratePeriod, RXStr'length, RX, RXing, RXStr);
	end procedure;

end TestbenchLibrary;