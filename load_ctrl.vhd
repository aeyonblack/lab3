-- ============================================================
-- load_ctrl.vhd  --  EAS410 Practical 3
-- UART load controller FSM.
--
-- Protocol (PC -> FPGA):
--   LOAD/RUN: [N] [N instruction bytes], where N is 0-8.
--   DUMP:     [0xFF] triggers a GP memory dump from IDLE or WAIT_DUMP.
--
-- Protocol (FPGA -> PC):
--   8 bytes: mem[8..15] (general-purpose memory contents)
--
-- States:
--   IDLE       : wait for N byte
--   LOAD       : receive N instruction bytes, write to prog mem
--   WAIT_DUMP  : assert cpu_run; wait for 0xFF trigger byte
--   DUMP_SEND  : pulse tx_start for current dump byte
--   DUMP_ARMED : wait for tx_busy to go HIGH (tx accepted)
--   DUMP_WAIT  : wait for tx_busy to go LOW  (tx complete)
-- ============================================================
LIBRARY ieee;
USE ieee.std_logic_1164.ALL;
USE ieee.numeric_std.ALL;

ENTITY load_ctrl IS
    PORT (
        clk          : IN  STD_LOGIC;
        rst          : IN  STD_LOGIC;
        rx_data      : IN  STD_LOGIC_VECTOR(7 DOWNTO 0);
        rx_done      : IN  STD_LOGIC;
        tx_data      : OUT STD_LOGIC_VECTOR(7 DOWNTO 0);
        tx_start     : OUT STD_LOGIC;
        tx_busy      : IN  STD_LOGIC;
        mem_we       : OUT STD_LOGIC;
        mem_addr     : OUT STD_LOGIC_VECTOR(3 DOWNTO 0);
        mem_data_in  : OUT STD_LOGIC_VECTOR(7 DOWNTO 0);
        mem_data_out : IN  STD_LOGIC_VECTOR(7 DOWNTO 0);
        cpu_done     : IN  STD_LOGIC;  -- CPU asserts when HALT reached
        cpu_run      : OUT STD_LOGIC;
        dumping      : OUT STD_LOGIC   -- '1' while sending GP dump bytes
    );
END load_ctrl;

ARCHITECTURE rtl OF load_ctrl IS

    TYPE state_t IS (IDLE, LOAD, WAIT_DUMP,
                     DUMP_SEND, DUMP_ARMED, DUMP_WAIT);
    SIGNAL state    : state_t := IDLE;
    SIGNAL n_reg    : INTEGER RANGE 0 TO 8 := 0;
    SIGNAL count    : INTEGER RANGE 0 TO 8 := 0;
    SIGNAL dump_ptr : INTEGER RANGE 0 TO 7 := 0;

BEGIN

    fsm : PROCESS(clk)
    BEGIN
        IF rising_edge(clk) THEN
            IF rst = '1' THEN
                state    <= IDLE;
                n_reg    <= 0;
                count    <= 0;
                dump_ptr <= 0;
            ELSE
                CASE state IS

                    WHEN IDLE =>
                        count <= 0;
                        IF rx_done = '1' THEN
                            IF rx_data = x"FF" THEN
                                dump_ptr <= 0;
                                state    <= DUMP_SEND;
                            ELSIF to_integer(unsigned(rx_data)) <= 8 THEN
                                n_reg <= to_integer(unsigned(rx_data));
                                state <= LOAD;
                            ELSE
                                -- Ignore invalid program lengths.
                                state <= IDLE;
                            END IF;
                        END IF;

                    WHEN LOAD =>
                        IF count = n_reg THEN
                            state <= WAIT_DUMP;
                        ELSIF rx_done = '1' THEN
                            count <= count + 1;
                        END IF;

                    WHEN WAIT_DUMP =>
                        -- Auto-trigger on HALT, or manual 0xFF from PC
                        IF cpu_done = '1' OR (rx_done = '1' AND rx_data = x"FF") THEN
                            dump_ptr <= 0;
                            state    <= DUMP_SEND;
                        END IF;

                    WHEN DUMP_SEND =>
                        state <= DUMP_ARMED;

                    WHEN DUMP_ARMED =>
                        IF tx_busy = '1' THEN
                            state <= DUMP_WAIT;
                        END IF;

                    WHEN DUMP_WAIT =>
                        IF tx_busy = '0' THEN
                            IF dump_ptr = 7 THEN
                                state <= IDLE;
                            ELSE
                                dump_ptr <= dump_ptr + 1;
                                state    <= DUMP_SEND;
                            END IF;
                        END IF;

                END CASE;
            END IF;
        END IF;
    END PROCESS;

    -- ── Combinational outputs ────────────────────────────────
    -- Memory address: prog area during LOAD, GP area during DUMP
    mem_addr <=
        std_logic_vector(to_unsigned(count, 4))
            WHEN state = LOAD ELSE
        std_logic_vector(to_unsigned(8 + dump_ptr, 4));

    mem_data_in <= rx_data;

    -- Write enable: only during LOAD when a byte has arrived
    -- and we haven't yet received all N bytes (count < n_reg)
    mem_we <= '1' WHEN (state = LOAD AND rx_done = '1'
                        AND count < n_reg) ELSE '0';

    -- TX: drive mem_data_out combinationally (memory is async read)
    tx_data  <= mem_data_out;
    tx_start <= '1' WHEN state = DUMP_SEND ELSE '0';

    -- CPU runs once all instructions are loaded
    cpu_run  <= '1' WHEN (state = WAIT_DUMP OR
                          state = DUMP_SEND  OR
                          state = DUMP_ARMED OR
                          state = DUMP_WAIT) ELSE '0';

    dumping  <= '1' WHEN (state = DUMP_SEND  OR
                          state = DUMP_ARMED OR
                          state = DUMP_WAIT) ELSE '0';

END rtl;
