-- ============================================================
-- lab3.vhd  --  EAS410 Practical 3  (Phase 2+ top level)
-- Structural wiring: baud_gen, uart_rx, uart_tx,
--                    memory, load_ctrl, cpu, alu.
--
-- Memory arbitration:
--   cpu_run=0 (LOAD phase):  load_ctrl drives memory
--   cpu_run=1 (RUN phase):   cpu       drives memory
-- LEDs show the CPU's CAR register during execution.
-- ============================================================
LIBRARY ieee;
USE ieee.std_logic_1164.ALL;

ENTITY lab3 IS
    PORT (
        FPGA_CLK1_50 : IN  STD_LOGIC;
        KEY          : IN  STD_LOGIC_VECTOR(1 DOWNTO 0);
        LED          : OUT STD_LOGIC_VECTOR(7 DOWNTO 0);
        UART_RXD     : IN  STD_LOGIC;
        UART_TXD     : OUT STD_LOGIC
    );
END lab3;

ARCHITECTURE structural OF lab3 IS

    SIGNAL clk, rst, os_tick         : STD_LOGIC;
    SIGNAL rx_data                   : STD_LOGIC_VECTOR(7 DOWNTO 0);
    SIGNAL rx_done                   : STD_LOGIC;
    SIGNAL tx_data                   : STD_LOGIC_VECTOR(7 DOWNTO 0);
    SIGNAL tx_start, tx_busy         : STD_LOGIC;
    SIGNAL cpu_run, cpu_done, dumping     : STD_LOGIC;

    -- Memory bus (muxed between load_ctrl and cpu)
    SIGNAL mem_we                    : STD_LOGIC;
    SIGNAL mem_addr                  : STD_LOGIC_VECTOR(3 DOWNTO 0);
    SIGNAL mem_data_in, mem_data_out : STD_LOGIC_VECTOR(7 DOWNTO 0);

    -- load_ctrl side
    SIGNAL ctrl_we                   : STD_LOGIC;
    SIGNAL ctrl_addr                 : STD_LOGIC_VECTOR(3 DOWNTO 0);
    SIGNAL ctrl_din                  : STD_LOGIC_VECTOR(7 DOWNTO 0);

    -- cpu side
    SIGNAL cpu_we                    : STD_LOGIC;
    SIGNAL cpu_addr                  : STD_LOGIC_VECTOR(3 DOWNTO 0);
    SIGNAL cpu_din                   : STD_LOGIC_VECTOR(7 DOWNTO 0);
    SIGNAL car_out                   : STD_LOGIC_VECTOR(7 DOWNTO 0);
    SIGNAL led_car                   : STD_LOGIC_VECTOR(7 DOWNTO 0) := (OTHERS => '0');

BEGIN

    clk <= FPGA_CLK1_50;
    rst <= NOT KEY(0);
    LED <= led_car;

    -- Latch the latest CPU CAR for display. The CPU resets when cpu_run=0
    -- between programs, so driving LEDs directly from car_out would erase the
    -- final HALT CAR too quickly for a physical demo.
    led_proc : PROCESS(clk)
    BEGIN
        IF rising_edge(clk) THEN
            IF rst = '1' THEN
                led_car <= (OTHERS => '0');
            ELSIF cpu_run = '1' THEN
                led_car <= car_out;
            END IF;
        END IF;
    END PROCESS;

    -- Memory arbitration:
    --   dumping=1 (DUMP states): load_ctrl reads GP addresses
    --   cpu_run=1, dumping=0 (WAIT_DUMP): CPU runs and owns bus
    --   cpu_run=0 (IDLE/LOAD): load_ctrl writes prog mem
    mem_we      <= ctrl_we   WHEN (cpu_run = '0' OR dumping = '1') ELSE cpu_we;
    mem_addr    <= ctrl_addr WHEN (cpu_run = '0' OR dumping = '1') ELSE cpu_addr;
    mem_data_in <= ctrl_din  WHEN (cpu_run = '0' OR dumping = '1') ELSE cpu_din;

    -- ── Instances ────────────────────────────────────────────
    bg : ENTITY work.baud_gen
        GENERIC MAP(CLK_FREQ => 50_000_000, BAUD_RATE => 115_200 * 16)
        PORT MAP(clk => clk, rst => rst, baud_tick => os_tick);

    rx : ENTITY work.uart_rx
        PORT MAP(clk => clk, rst => rst, rx => UART_RXD,
                 os_tick => os_tick,
                 rx_data => rx_data, rx_done => rx_done);

    tx : ENTITY work.uart_tx
        GENERIC MAP(CLK_FREQ => 50_000_000, BAUD_RATE => 115_200)
        PORT MAP(clk => clk, rst => rst,
                 tx_data => tx_data, tx_start => tx_start,
                 tx => UART_TXD, tx_busy => tx_busy);

    mem : ENTITY work.memory
        PORT MAP(clk => clk, we => mem_we,
                 addr     => mem_addr,
                 data_in  => mem_data_in,
                 data_out => mem_data_out);

    ctrl : ENTITY work.load_ctrl
        PORT MAP(clk => clk, rst => rst,
                 rx_data => rx_data, rx_done => rx_done,
                 tx_data => tx_data, tx_start => tx_start,
                 tx_busy  => tx_busy,
                 mem_we       => ctrl_we,
                 mem_addr     => ctrl_addr,
                 mem_data_in  => ctrl_din,
                 mem_data_out => mem_data_out,
                 cpu_done     => cpu_done,
                 cpu_run      => cpu_run,
                 dumping      => dumping);

    cpu_inst : ENTITY work.cpu
        PORT MAP(clk => clk, rst => rst,
                 cpu_run      => cpu_run,
                 cpu_done     => cpu_done,
                 mem_addr     => cpu_addr,
                 mem_data_in  => cpu_din,
                 mem_data_out => mem_data_out,
                 mem_we       => cpu_we,
                 car_out      => car_out);

END structural;
