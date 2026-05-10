-- ============================================================
-- alu.vhd  --  EAS410 Practical 3
-- Combinational ALU: addition and subtraction only.
-- Inputs: D0 (a) and AOR (b).  op=0 → ADD, op=1 → SUB.
-- ============================================================
LIBRARY ieee;
USE ieee.std_logic_1164.ALL;
USE ieee.numeric_std.ALL;

ENTITY alu IS
    PORT (
        a      : IN  STD_LOGIC_VECTOR(7 DOWNTO 0);
        b      : IN  STD_LOGIC_VECTOR(7 DOWNTO 0);
        op     : IN  STD_LOGIC;
        result : OUT STD_LOGIC_VECTOR(7 DOWNTO 0)
    );
END alu;

ARCHITECTURE rtl OF alu IS
BEGIN
    result <= STD_LOGIC_VECTOR(unsigned(a) + unsigned(b)) WHEN op = '0'
         ELSE STD_LOGIC_VECTOR(unsigned(a) - unsigned(b));
END rtl;
