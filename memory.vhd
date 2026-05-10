-- ============================================================
-- memory.vhd  --  EAS410 Practical 3
-- 16-location x 8-bit RAM.
--   [0..7]  = program memory (instructions loaded by UART)
--   [8..15] = general-purpose memory (read/written by CPU)
-- Synchronous write, asynchronous read.
-- ============================================================
LIBRARY ieee;
USE ieee.std_logic_1164.ALL;
USE ieee.numeric_std.ALL;

ENTITY memory IS
    PORT (
        clk      : IN  STD_LOGIC;
        we       : IN  STD_LOGIC;
        addr     : IN  STD_LOGIC_VECTOR(3 DOWNTO 0);
        data_in  : IN  STD_LOGIC_VECTOR(7 DOWNTO 0);
        data_out : OUT STD_LOGIC_VECTOR(7 DOWNTO 0)
    );
END memory;

ARCHITECTURE rtl OF memory IS
    TYPE mem_t IS ARRAY(0 TO 15) OF STD_LOGIC_VECTOR(7 DOWNTO 0);
    SIGNAL mem : mem_t := (OTHERS => (OTHERS => '0'));
BEGIN
    PROCESS(clk)
    BEGIN
        IF rising_edge(clk) THEN
            IF we = '1' THEN
                mem(to_integer(unsigned(addr))) <= data_in;
            END IF;
        END IF;
    END PROCESS;

    data_out <= mem(to_integer(unsigned(addr)));
END rtl;
