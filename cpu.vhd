-- ============================================================
-- cpu.vhd  --  EAS410 Practical 3
--
-- Microprogrammed CPU.
--
-- Registers:  D0, D1 (8-bit data)
--             PC  (4-bit program counter, prog mem 0-7)
--             IR  (8-bit instruction register)
--             MAR (4-bit memory address register)
--             MBR (8-bit memory buffer register)
--             AOR (8-bit ALU operand register)
--             CAR (6-bit control address register)
--
-- Instruction encoding (8-bit):
--   IR[7]   = mode  : 0=absolute, 1=literal
--   IR[6:4] = opcode: 001=LDA 010=STA 011=ADD 100=SUB
--                     101=MUL 110=BRA 111=HALT
--   IR[3:0] = operand (logical address 0-7, or literal 0-15)
--
-- Microinstruction word: 21 bits  (20 downto 0)
--   Bit  0 : ld_mar_pc    MAR <- PC
--   Bit  1 : ld_mbr_mem   MBR <- mem[MAR]  (async read)
--   Bit  2 : ld_ir_mbr    IR  <- MBR
--   Bit  3 : inc_pc       PC  <- PC + 1
--   Bit  4 : ld_mar_ir    MAR <- "1" & IR[2:0]  (physical = 8+logical)
--   Bit  5 : ld_d0_mbr    D0  <- MBR
--   Bit  6 : ld_mbr_d0    MBR <- D0
--   Bit  7 : wr_mem       mem[MAR] <- MBR  (combinational WE)
--   Bit  8 : ld_aor_mbr   AOR <- MBR
--   Bit  9 : ld_d0_alu    D0  <- ALU result
--   Bit 10 : alu_op       0=ADD, 1=SUB  (D0 op AOR)
--   Bit 11 : ld_d1_mbr    D1  <- MBR
--   Bit 12 : dec_d1       D1  <- D1 - 1
--   Bit 13 : ld_aor_d0    AOR <- D0
--   Bit 14 : ld_pc_ir     PC  <- IR[3:0]  (BRA)
--   Bit 15 : ld_d0_ir     D0  <- IR[3:0]  (LDA literal)
--   Bit 16 : ld_aor_ir    AOR <- IR[3:0]  (ADD/SUB literal)
--   Bit 17 : ld_d1_ir     D1  <- IR[3:0]  (MUL literal)
--   Bit 18 : halt         assert cpu_done, hold CAR
--   Bits 20:19 next_sel   00=seq  01=dispatch  10=mul_loop  11=fetch
--
-- next_sel=10 (mul_loop): if old D1=1 goto FETCH else goto loop addr
--   CAR=30 loops back to 29 (MUL abs)
--   CAR=35 loops back to 34 (MUL lit)
-- ============================================================
LIBRARY ieee;
USE ieee.std_logic_1164.ALL;
USE ieee.numeric_std.ALL;

ENTITY cpu IS
    PORT (
        clk          : IN  STD_LOGIC;
        rst          : IN  STD_LOGIC;
        cpu_run      : IN  STD_LOGIC;
        cpu_done     : OUT STD_LOGIC;
        -- Memory interface
        mem_addr     : OUT STD_LOGIC_VECTOR(3 DOWNTO 0);
        mem_data_in  : OUT STD_LOGIC_VECTOR(7 DOWNTO 0);
        mem_data_out : IN  STD_LOGIC_VECTOR(7 DOWNTO 0);
        mem_we       : OUT STD_LOGIC;
        -- CAR for LED display
        car_out      : OUT STD_LOGIC_VECTOR(7 DOWNTO 0)
    );
END cpu;

ARCHITECTURE rtl OF cpu IS

    -- ── Control memory ───────────────────────────────────────
    SUBTYPE uword_t IS STD_LOGIC_VECTOR(20 DOWNTO 0);
    TYPE    ctrl_mem_t IS ARRAY(0 TO 37) OF uword_t;

    --  Bit position map (string index = 20 - bit_number):
    --  S[0]=bit20=ns1  S[1]=bit19=ns0  S[2]=bit18=halt
    --  S[3]=bit17=ld_d1_ir  S[4]=bit16=ld_aor_ir  S[5]=bit15=ld_d0_ir
    --  S[6]=bit14=ld_pc_ir  S[7]=bit13=ld_aor_d0  S[8]=bit12=dec_d1
    --  S[9]=bit11=ld_d1_mbr S[10]=bit10=alu_op   S[11]=bit9=ld_d0_alu
    --  S[12]=bit8=ld_aor_mbr S[13]=bit7=wr_mem   S[14]=bit6=ld_mbr_d0
    --  S[15]=bit5=ld_d0_mbr  S[16]=bit4=ld_mar_ir S[17]=bit3=inc_pc
    --  S[18]=bit2=ld_ir_mbr  S[19]=bit1=ld_mbr_mem S[20]=bit0=ld_mar_pc
    CONSTANT ctrl_mem : ctrl_mem_t := (
        -- ── FETCH (CAR 0-4) ──────────────────────────────────
        0  => "000000000000000000001",  -- ld_mar_pc
        1  => "000000000000000000010",  -- ld_mbr_mem
        2  => "000000000000000000100",  -- ld_ir_mbr
        3  => "000000000000000001000",  -- inc_pc
        4  => "010000000000000000000",  -- next_sel=01 (dispatch)
        -- ── LDA absolute (CAR 5-7) ───────────────────────────
        5  => "000000000000000010000",  -- ld_mar_ir   [S16=1]
        6  => "000000000000000000010",  -- ld_mbr_mem  [S19=1]
        7  => "110000000000000100000",  -- ld_d0_mbr   [S15=1], ns=11
        -- ── LDA literal (CAR 8) ──────────────────────────────
        8  => "110001000000000000000",  -- ld_d0_ir    [S5=1],  ns=11
        -- ── STA absolute (CAR 9-11) ──────────────────────────
        9  => "000000000000000010000",  -- ld_mar_ir   [S16=1]
        10 => "000000000000001000000",  -- ld_mbr_d0   [S14=1]
        11 => "110000000000010000000",  -- wr_mem      [S13=1], ns=11
        -- ── ADD absolute (CAR 12-15) ─────────────────────────
        12 => "000000000000000010000",  -- ld_mar_ir
        13 => "000000000000000000010",  -- ld_mbr_mem
        14 => "000000000000100000000",  -- ld_aor_mbr  [S12=1]
        15 => "110000000001000000000",  -- ld_d0_alu ADD [S11=1,S10=0], ns=11
        -- ── ADD literal (CAR 16-17) ──────────────────────────
        16 => "000010000000000000000",  -- ld_aor_ir   [S4=1]
        17 => "110000000001000000000",  -- ld_d0_alu ADD, ns=11
        -- ── SUB absolute (CAR 18-21) ─────────────────────────
        18 => "000000000000000010000",  -- ld_mar_ir
        19 => "000000000000000000010",  -- ld_mbr_mem
        20 => "000000000000100000000",  -- ld_aor_mbr
        21 => "110000000011000000000",  -- ld_d0_alu SUB [S11=1,S10=1], ns=11
        -- ── SUB literal (CAR 22-23) ──────────────────────────
        22 => "000010000000000000000",  -- ld_aor_ir
        23 => "110000000011000000000",  -- ld_d0_alu SUB, ns=11
        -- ── MUL absolute (CAR 24-30) ─────────────────────────
        -- Strategy: AOR<-D0, D0<-D0-AOR=0, D1<-MBR(multiplier)
        -- Loop:  D0<-D0+AOR, D1--; exit when OLD D1=1 (post-dec D1=0)
        24 => "000000000000000010000",  -- ld_mar_ir
        25 => "000000000000000000010",  -- ld_mbr_mem
        26 => "000000010000000000000",  -- ld_aor_d0  [S7=1]
        27 => "000000000011000000000",  -- ld_d0_alu SUB: D0<-D0-AOR=0
        28 => "000000000100000000000",  -- ld_d1_mbr  [S9=1]
        29 => "000000000001000000000",  -- ld_d0_alu ADD (loop body)
        30 => "100000001000000000000",  -- dec_d1 [S8=1], next_sel=10
        -- ── MUL literal (CAR 31-35) ──────────────────────────
        31 => "000000010000000000000",  -- ld_aor_d0
        32 => "000000000011000000000",  -- ld_d0_alu SUB: D0<-0
        33 => "000100000000000000000",  -- ld_d1_ir  [S3=1]
        34 => "000000000001000000000",  -- ld_d0_alu ADD (loop body)
        35 => "100000001000000000000",  -- dec_d1, next_sel=10
        -- ── BRA (CAR 36) ─────────────────────────────────────
        36 => "110000100000000000000",  -- ld_pc_ir [S6=1], ns=11
        -- ── HALT (CAR 37) ────────────────────────────────────
        37 => "001000000000000000000"   -- halt (bit18), next_sel=00 (hold)
    );

    -- ── Registers ────────────────────────────────────────────
    SIGNAL PC  : STD_LOGIC_VECTOR(3 DOWNTO 0) := (OTHERS => '0');
    SIGNAL IR  : STD_LOGIC_VECTOR(7 DOWNTO 0) := (OTHERS => '0');
    SIGNAL MAR : STD_LOGIC_VECTOR(3 DOWNTO 0) := (OTHERS => '0');
    SIGNAL MBR : STD_LOGIC_VECTOR(7 DOWNTO 0) := (OTHERS => '0');
    SIGNAL D0  : STD_LOGIC_VECTOR(7 DOWNTO 0) := (OTHERS => '0');
    SIGNAL D1  : STD_LOGIC_VECTOR(7 DOWNTO 0) := (OTHERS => '0');
    SIGNAL AOR : STD_LOGIC_VECTOR(7 DOWNTO 0) := (OTHERS => '0');
    SIGNAL CAR : INTEGER RANGE 0 TO 63 := 0;

    -- ── Current microinstruction fields ──────────────────────
    SIGNAL uw         : uword_t;
    SIGNAL ld_mar_pc  : STD_LOGIC;
    SIGNAL ld_mbr_mem : STD_LOGIC;
    SIGNAL ld_ir_mbr  : STD_LOGIC;
    SIGNAL inc_pc     : STD_LOGIC;
    SIGNAL ld_mar_ir  : STD_LOGIC;
    SIGNAL ld_d0_mbr  : STD_LOGIC;
    SIGNAL ld_mbr_d0  : STD_LOGIC;
    SIGNAL wr_mem_s   : STD_LOGIC;
    SIGNAL ld_aor_mbr : STD_LOGIC;
    SIGNAL ld_d0_alu  : STD_LOGIC;
    SIGNAL alu_op     : STD_LOGIC;
    SIGNAL ld_d1_mbr  : STD_LOGIC;
    SIGNAL dec_d1     : STD_LOGIC;
    SIGNAL ld_aor_d0  : STD_LOGIC;
    SIGNAL ld_pc_ir   : STD_LOGIC;
    SIGNAL ld_d0_ir   : STD_LOGIC;
    SIGNAL ld_aor_ir  : STD_LOGIC;
    SIGNAL ld_d1_ir   : STD_LOGIC;
    SIGNAL halt       : STD_LOGIC;
    SIGNAL next_sel   : STD_LOGIC_VECTOR(1 DOWNTO 0);

    -- ── ALU ──────────────────────────────────────────────────
    SIGNAL alu_result : STD_LOGIC_VECTOR(7 DOWNTO 0);

    -- ── Decoder output ───────────────────────────────────────
    SIGNAL dispatch_car : INTEGER RANGE 0 TO 63;

BEGIN

    -- ── Unpack current microinstruction ──────────────────────
    uw         <= ctrl_mem(CAR) WHEN CAR <= 37 ELSE (OTHERS => '0');
    ld_mar_pc  <= uw(0);
    ld_mbr_mem <= uw(1);
    ld_ir_mbr  <= uw(2);
    inc_pc     <= uw(3);
    ld_mar_ir  <= uw(4);
    ld_d0_mbr  <= uw(5);
    ld_mbr_d0  <= uw(6);
    wr_mem_s   <= uw(7);
    ld_aor_mbr <= uw(8);
    ld_d0_alu  <= uw(9);
    alu_op     <= uw(10);
    ld_d1_mbr  <= uw(11);
    dec_d1     <= uw(12);
    ld_aor_d0  <= uw(13);
    ld_pc_ir   <= uw(14);
    ld_d0_ir   <= uw(15);
    ld_aor_ir  <= uw(16);
    ld_d1_ir   <= uw(17);
    halt       <= uw(18);
    next_sel   <= uw(20 DOWNTO 19);

    -- ── Top decoder (IR → starting CAR) ─────────────────────
    WITH IR(7) & IR(6 DOWNTO 4) SELECT
        dispatch_car <=
            5  WHEN "0001",   -- LDA abs
            8  WHEN "1001",   -- LDA lit
            9  WHEN "0010",   -- STA abs
            12 WHEN "0011",   -- ADD abs
            16 WHEN "1011",   -- ADD lit
            18 WHEN "0100",   -- SUB abs
            22 WHEN "1100",   -- SUB lit
            24 WHEN "0101",   -- MUL abs
            31 WHEN "1101",   -- MUL lit
            36 WHEN "0110",   -- BRA
            36 WHEN "1110",   -- BRA (mode bit irrelevant)
            37 WHEN "0111",   -- HALT
            37 WHEN "1111",   -- HALT
            0  WHEN OTHERS;

    -- ── ALU (combinational) ──────────────────────────────────
    alu_inst : ENTITY work.alu
        PORT MAP(a => D0, b => AOR, op => alu_op, result => alu_result);

    -- ── Combinational memory outputs ─────────────────────────
    mem_addr    <= MAR;
    mem_data_in <= MBR;
    mem_we      <= wr_mem_s WHEN cpu_run = '1' ELSE '0';

    cpu_done    <= halt WHEN cpu_run = '1' ELSE '0';
    car_out     <= STD_LOGIC_VECTOR(to_unsigned(CAR, 8));

    -- ── Clocked register updates ─────────────────────────────
    reg_proc : PROCESS(clk)
    BEGIN
        IF rising_edge(clk) THEN
            IF rst = '1' OR cpu_run = '0' THEN
                PC  <= (OTHERS => '0');
                IR  <= (OTHERS => '0');
                MAR <= (OTHERS => '0');
                MBR <= (OTHERS => '0');
                D0  <= (OTHERS => '0');
                D1  <= (OTHERS => '0');
                AOR <= (OTHERS => '0');
                CAR <= 0;
            ELSE
                -- ── Apply current microinstruction ───────────
                IF ld_mar_pc  = '1' THEN MAR <= PC; END IF;
                IF ld_mbr_mem = '1' THEN MBR <= mem_data_out; END IF;
                IF ld_ir_mbr  = '1' THEN IR  <= MBR; END IF;
                IF inc_pc     = '1' THEN PC  <= STD_LOGIC_VECTOR(unsigned(PC) + 1); END IF;
                IF ld_mar_ir  = '1' THEN MAR <= '1' & IR(2 DOWNTO 0); END IF;
                IF ld_d0_mbr  = '1' THEN D0  <= MBR; END IF;
                IF ld_mbr_d0  = '1' THEN MBR <= D0; END IF;
                IF ld_aor_mbr = '1' THEN AOR <= MBR; END IF;
                IF ld_d0_alu  = '1' THEN D0  <= alu_result; END IF;
                IF ld_d1_mbr  = '1' THEN D1  <= MBR; END IF;
                IF dec_d1     = '1' THEN D1  <= STD_LOGIC_VECTOR(unsigned(D1) - 1); END IF;
                IF ld_aor_d0  = '1' THEN AOR <= D0; END IF;
                IF ld_pc_ir   = '1' THEN PC  <= IR(3 DOWNTO 0); END IF;
                IF ld_d0_ir   = '1' THEN D0  <= "0000" & IR(3 DOWNTO 0); END IF;
                IF ld_aor_ir  = '1' THEN AOR <= "0000" & IR(3 DOWNTO 0); END IF;
                IF ld_d1_ir   = '1' THEN D1  <= "0000" & IR(3 DOWNTO 0); END IF;

                -- ── Advance CAR ──────────────────────────────
                IF halt = '1' THEN
                    CAR <= 37;  -- hold in HALT forever
                ELSE
                    CASE next_sel IS
                        WHEN "00" => CAR <= CAR + 1;
                        WHEN "01" => CAR <= dispatch_car;
                        WHEN "10" =>
                            IF D1 = x"01" THEN
                                -- D1 is about to become 0 after this dec: done
                                CAR <= 0;
                            ELSIF CAR = 30 THEN
                                CAR <= 29;   -- MUL abs loop
                            ELSE
                                CAR <= 34;   -- MUL lit loop
                            END IF;
                        WHEN OTHERS => CAR <= 0;  -- next_sel=11: return to FETCH
                    END CASE;
                END IF;
            END IF;
        END IF;
    END PROCESS;

END rtl;
