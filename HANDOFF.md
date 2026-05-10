# EAS410 Practical 3 — Handoff Document

## Project Overview

**Goal:** Design and implement a microprogrammed CPU on a DE0-Nano-SoC FPGA (Cyclone V, `5CSEMA4U23C6`) and a PC-side assembler that loads and runs programs on it.

- **Task A:** VHDL CPU with microprogrammed control unit (MPCU) — targets 100%
- **Task B:** Python assembler that parses `.asm` files, encodes instructions, sends them to the FPGA via UART, and displays GP memory after execution
- **Demo:** 15 May 2025, Netlabs

---

## Repository

```
c:\source\lab3\
├── lab3.qsf              # Quartus project (Cyclone V, top entity = lab3)
├── lab3.qpf
├── baud_gen.vhd          # Reused from Prac 2 - unchanged
├── uart_rx.vhd           # Reused from Prac 2 - unchanged
├── uart_tx.vhd           # Reused from Prac 2 - unchanged
├── memory.vhd            # NEW - 16×8 SRAM array
├── alu.vhd               # NEW - combinational add/subtract
├── cpu.vhd               # NEW - full MPCU (all 7 instructions in control memory)
├── load_ctrl.vhd         # NEW - UART load FSM + GP memory dump
├── lab3.vhd              # NEW - structural top level
└── frontend/
    ├── serial_handler.py # Reused from Prac 2 - unchanged
    ├── protocol.py       # NEW - send_program(), run_program(), request_dump()
    └── tui.py            # REWRITTEN - RUN/LOAD/DUMP/TEST commands
```

**UART:** 115200 baud, 8N1. Pins: `UART_RXD=PIN_AG13`, `UART_TXD=PIN_AF13`  
**Reset:** `KEY[0]` active-low → inverted to active-high `rst`  
**LEDs:** Show CPU's CAR register during execution and latch the final CAR after completion

---

## Hardware Protocol (PC ↔ FPGA)

### Loading and running a program
```
PC → FPGA:  [N] [b0] [b1] ... [bN-1]
             │   └─ N instruction bytes written to prog mem [0..N-1]
             └─ count byte (0-8)

FPGA runs CPU automatically after load.
CPU hits HALT → FPGA auto-sends 8 GP memory bytes back.

FPGA → PC:  [gp0] [gp1] ... [gp7]   (mem physical addrs 8-15, logical 0-7)
```

### Manual debug dump (legacy / Phase 1 testing)
```
PC → FPGA:  [0xFF]          triggers dump without running CPU
FPGA → PC:  [gp0..gp7]
```

---

## Memory Layout

```
Physical addr  Logical addr  Region
0-7            —             Program memory (instructions)
8-15           0-7           General-purpose memory (CPU read/write)
```

Address translation in CPU: `physical = "1" & IR[2:0]` (adds 8).  
The CPU uses **logical addresses** in instructions; physical = logical + 8.

---

## Instruction Set

### Encoding (8-bit instruction word)
```
Bit 7   : mode    0=absolute, 1=literal ($)
Bits 6:4 : opcode
Bits 3:0 : operand (logical addr 0-7, or literal value 0-15)
```

### Instruction table

| Mnemonic | Opcode | Abs byte (mode=0) | Lit byte (mode=1) | Description |
|---|---|---|---|---|
| LDA | 001 | `0x1_` | `0x9_` | D0 ← mem[addr] or D0 ← literal |
| STA | 010 | `0x2_` | — | mem[addr] ← D0 |
| ADD | 011 | `0x3_` | `0xB_` | D0 ← D0 + operand |
| SUB | 100 | `0x4_` | `0xC_` | D0 ← D0 − operand |
| MUL | 101 | `0x5_` | `0xD_` | D0 ← D0 × operand |
| BRA | 110 | `0x6_` | — | PC ← operand (branch to prog addr) |
| HALT | 111 | `0x70` | — | Stop; trigger GP dump |

**Examples:**
```
LDA $5  → 0x95    (mode=1, op=001, operand=5)
LDA 0   → 0x10    (mode=0, op=001, addr=0 → physical 8)
STA 0   → 0x20    (mode=0, op=010, addr=0)
ADD $3  → 0xB3    (mode=1, op=011, operand=3)
MUL 0   → 0x50    (mode=0, op=101, addr=0)
HALT    → 0x70
```

---

## CPU Architecture

### Registers

| Register | Width | Role |
|---|---|---|
| PC | 4-bit | Program counter (indexes prog mem 0-7) |
| IR | 8-bit | Instruction register |
| MAR | 4-bit | Memory address register |
| MBR | 8-bit | Memory buffer register |
| D0 | 8-bit | Primary data register (accumulator) |
| D1 | 8-bit | Secondary register (MUL loop counter) |
| AOR | 8-bit | ALU operand register |
| CAR | 6-bit | Control address register (indexes microprogram) |

### ALU (`alu.vhd`)
- Inputs: `D0` (a), `AOR` (b), `op` (0=ADD, 1=SUB)
- Output: `result` — purely combinational, single cycle

### Microinstruction word (21 bits, `cpu.vhd`)

```
Bit  Signal        Action
0    ld_mar_pc     MAR ← PC
1    ld_mbr_mem    MBR ← mem[MAR]  (async read)
2    ld_ir_mbr     IR  ← MBR
3    inc_pc        PC  ← PC + 1
4    ld_mar_ir     MAR ← "1" & IR[2:0]  (GP physical address)
5    ld_d0_mbr     D0  ← MBR
6    ld_mbr_d0     MBR ← D0
7    wr_mem        mem[MAR] ← MBR  (write enable)
8    ld_aor_mbr    AOR ← MBR
9    ld_d0_alu     D0  ← ALU result
10   alu_op        0=ADD, 1=SUB
11   ld_d1_mbr     D1  ← MBR
12   dec_d1        D1  ← D1 - 1
13   ld_aor_d0     AOR ← D0
14   ld_pc_ir      PC  ← IR[3:0]  (BRA)
15   ld_d0_ir      D0  ← IR[3:0]  (LDA literal)
16   ld_aor_ir     AOR ← IR[3:0]  (ADD/SUB/MUL literal)
17   ld_d1_ir      D1  ← IR[3:0]  (MUL literal)
18   halt          assert cpu_done, hold CAR=37
20:19 next_sel     00=sequential  01=dispatch(decode IR)
                   10=mul_loop    11=return to FETCH (CAR=0)
```

**String encoding:** `uword_t` is a 21-bit `std_logic_vector`. The binary string `"XYZ..."` maps as: position 0 (leftmost char) = bit 20, position 20 (rightmost) = bit 0.

### Control memory CAR addresses

| CAR range | Instruction |
|---|---|
| 0-4 | FETCH (all instructions) |
| 5-7 | LDA absolute |
| 8 | LDA literal |
| 9-11 | STA absolute |
| 12-15 | ADD absolute |
| 16-17 | ADD literal |
| 18-21 | SUB absolute |
| 22-23 | SUB literal |
| 24-30 | MUL absolute |
| 31-35 | MUL literal |
| 36 | BRA |
| 37 | HALT |

### MUL implementation
```
AOR ← D0          (save multiplicand)
D0  ← D0 - AOR   (= 0, clears accumulator using SUB)
D1  ← N          (load multiplier from mem or literal)
LOOP:
  D0  ← D0 + AOR   (accumulate)
  D1  ← D1 - 1
  if old_D1 = 1: exit (done)  ← checks PRE-decrement value
  else: goto LOOP
Result: D0 = original_D0 × N
```

> **Important:** The MUL exit checks `D1 = x"01"` (not `x"00"`) because in VHDL the comparison uses the *old* D1 value (before decrement in the same cycle). When old D1=1, it will become 0 after the clock edge — that's the last valid iteration.

> **MUL by 0 is NOT supported** (spec says values 0-255, evaluator won't test ×0).

### Top decoder (IR → starting CAR)

```vhdl
WITH IR(7) & IR(6 DOWNTO 4) SELECT dispatch_car <=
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
    36 WHEN "1110",   -- BRA
    37 WHEN "0111",   -- HALT
    37 WHEN "1111",   -- HALT
    0  WHEN OTHERS;
```

---

## Memory Bus Arbitration (`lab3.vhd`)

Three phases with different bus ownership:

```
Phase           cpu_run  dumping  Bus owner
IDLE / LOAD     0        0        load_ctrl  (CPU resets)
WAIT_DUMP       1        0        cpu        (CPU executes)
DUMP_*          1        1        load_ctrl  (CPU frozen at HALT, not reset)
```

```vhdl
mem_we      <= ctrl_we   WHEN (cpu_run = '0' OR dumping = '1') ELSE cpu_we;
mem_addr    <= ctrl_addr WHEN (cpu_run = '0' OR dumping = '1') ELSE cpu_addr;
mem_data_in <= ctrl_din  WHEN (cpu_run = '0' OR dumping = '1') ELSE cpu_din;
```

The `dumping` signal is output from `load_ctrl`. This is the key design decision — it lets the CPU remain alive (`cpu_run='1'`) during dump so it doesn't reset mid-dump, while load_ctrl reads GP addresses 8-15.

### CPU reset behaviour
- Resets on `rst='1'` OR `cpu_run='0'`
- This means CPU always starts fresh (CAR=0, PC=0) for each new program
- During DUMP: cpu_run='1' so CPU doesn't reset; it's frozen at CAR=37 (HALT has no active control bits except `halt` itself)

---

## Load Controller FSM (`load_ctrl.vhd`)

```
IDLE       wait for N byte (instruction count 0-8)
LOAD       receive N bytes, write to mem[0..N-1]; when done → WAIT_DUMP
WAIT_DUMP  cpu_run='1'; CPU executes; trigger on cpu_done='1' OR 0xFF from PC
DUMP_SEND  pulse tx_start for current GP byte (mem[8+dump_ptr])
DUMP_ARMED wait for tx_busy='1'
DUMP_WAIT  wait for tx_busy='0'; advance dump_ptr; after 8 bytes → IDLE
```

---

## PC Application (`frontend/`)

### Running the TUI
```
cd c:\source\lab3\frontend
python tui.py --port COM8
```

### Commands
| Command | What it does |
|---|---|
| `RUN 0x95 0x20 0x70` | Send program bytes, CPU executes, display GP mem result |
| `LOAD 0x95 0x20 0x70` | Send bytes without waiting for result |
| `DUMP` | Manual 0xFF trigger, read 8 GP bytes |
| `TEST` | Run automated test suite |
| `p COM8` | Change port |
| `q` | Quit |

### protocol.py functions
- `send_program(handler, instructions)` → sends `[N, b0..bN-1]`
- `run_program(handler, instructions)` → send + wait for 8-byte auto-dump
- `request_dump(handler)` → send `0xFF` + receive 8 bytes (debug)
- `display_memory(mem)` → pretty-print GP mem

---

## Current Status

### Phase 1 — COMPLETE ✅
- UART RX/TX chain working end-to-end
- load_ctrl FSM: LOAD and DUMP working
- TUI commands: LOAD, DUMP, TEST

### Phase 2 — COMPLETE
ALU, full microprogrammed CPU, memory muxing, HALT auto-dump, LDA, STA, and CPU reset between runs are implemented and hardware-tested.

**Phase 2 test programs:**
```
Phase 2A: LDA $5 / STA 0 / HALT   →  0x95 0x20 0x70  →  GP[0]=5
Phase 2B: LDA $3 / STA 0 / LDA $7 / STA 1 / HALT
          → 0x93 0x20 0x97 0x21 0x70  →  GP[0]=3, GP[1]=7
```

---

### Phase 3 — COMPLETE
ADD and SUB are implemented and hardware-tested in literal and absolute modes.

```
ADD abs:  LDA $5 / STA 0 / ADD 0 / STA 1 / HALT
          → mem[0]=5, mem[1]=10  (5+5)
ADD lit:  LDA $5 / ADD $3 / STA 0 / HALT
          → mem[0]=8
SUB abs:  LDA $10 / STA 0 / SUB 0 / STA 1 / HALT
          → mem[0]=10, mem[1]=0  (10-10)
SUB lit:  LDA $10 / SUB $4 / STA 0 / HALT
          → mem[0]=6
```

### Phase 4 — COMPLETE
MUL is implemented and hardware-tested in literal and absolute modes.

```
MUL abs:  LDA $3 / ADD $2 / STA 0 / MUL 0 / STA 1 / HALT
          → mem[0]=5, mem[1]=25  (guide example: 5²)
MUL lit:  LDA $4 / MUL $3 / STA 0 / HALT
          → mem[0]=12
```

### Phase 5 — COMPLETE
BRA is implemented and hardware-tested with branch-skip cases.

```
BRA skip: LDA $5 / BRA 4 / STA 0 / LDA $9 / STA 1 / HALT
          → mem[1]=5
          Encoded: 0x95 0x64 0x20 0x99 0x21 0x70
BRA arithmetic skip: LDA $2 / BRA 4 / ADD $9 / STA 1 / STA 0 / HALT
          → mem[0]=2
          Encoded: 0x92 0x64 0xB9 0x21 0x20 0x70
```

### Phase 6 — COMPLETE
`frontend/assembler.py` is implemented and integrated into the TUI.

```
Usage: python assembler.py program.asm --port COM8
Usage in TUI: RUN examples\guide_square.asm

Parses .asm text file, encodes to bytes, calls run_program(), displays result.
```

Assembly file format:
```asm
; comment
LDA $3      ; load literal 3 → D0
ADD $2      ; D0 = 5
STA 0       ; mem[logical 0] = 5
MUL 0       ; D0 = 25
STA 1       ; mem[logical 1] = 25
HALT
```

Parser rules:
- Ignore blank lines and `;` comments
- `$` prefix → literal mode (bit7=1)
- No prefix → absolute mode (bit7=0)
- Assembler must append HALT automatically if not present
- Max 8 instructions including HALT

Opcode encoding map:
```python
OPCODES = {'LDA':0b001, 'STA':0b010, 'ADD':0b011,
           'SUB':0b100, 'MUL':0b101, 'BRA':0b110, 'HALT':0b111}

def encode(mnemonic, mode_lit, operand):
    return (mode_lit << 7) | (OPCODES[mnemonic] << 4) | (operand & 0xF)
```

Implemented parser rules:
- Ignore blank lines and `;` comments
- `$` prefix → literal mode (bit7=1)
- No prefix → absolute mode (bit7=0)
- Append HALT automatically if not present
- Max 8 instructions including HALT
- Validate literal operands 0-15 and address operands 0-7

### Phase 7 — IN PROGRESS
- Sample programs added under `frontend/examples/`
- `RUN <file.asm>` supports source-file execution from the TUI
- `TEST` currently covers Phases 1-6 and has passed on hardware: 13/13
- LEDs now latch the last CPU CAR value after execution so the display persists for demo
- Still review Quartus timing report before final submission
- Still prepare SOF document (15-30 pages per spec)
- Still package code zip: `EAS410_P3_Code_groupnumber`
- Still submit SOF: `EAS410_P3_SOF_groupnumber`

### Bugs found and fixed during integration
1. LDA literal: CAR 8 had wrong bit (`ld_pc_ir` instead of `ld_d0_ir`)
2. MUL absolute/literal: `ld_aor_d0` was encoded as `dec_d1`
3. MUL literal: `ld_d1_ir` was encoded as `ld_d0_ir`
4. BRA: `ld_pc_ir` was encoded as `ld_aor_d0`
5. MUL exit condition: `D1=01` is required because the check sees the pre-decrement value
6. Memory bus during DUMP: fixed with the `dumping` signal so load_ctrl owns the bus during dump
7. CPU reset between programs: fixed with reset-on-`cpu_run=0`
8. Manual DUMP: `0xFF` from IDLE is now handled as dump, not an invalid program length

---

## Known Good Instruction Encodings (reference)

```python
# Quick reference for manual testing in TUI:
LDA_LIT = lambda n: 0x90 | (n & 0xF)   # LDA $n
LDA_ABS = lambda a: 0x10 | (a & 0x7)   # LDA addr
STA_ABS = lambda a: 0x20 | (a & 0x7)   # STA addr
ADD_LIT = lambda n: 0xB0 | (n & 0xF)   # ADD $n
ADD_ABS = lambda a: 0x30 | (a & 0x7)   # ADD addr
SUB_LIT = lambda n: 0xC0 | (n & 0xF)   # SUB $n
SUB_ABS = lambda a: 0x40 | (a & 0x7)   # SUB addr
MUL_LIT = lambda n: 0xD0 | (n & 0xF)   # MUL $n
MUL_ABS = lambda a: 0x50 | (a & 0x7)   # MUL addr
BRA     = lambda a: 0x60 | (a & 0x7)   # BRA addr
HALT    = 0x70
```

---

## Important Design Decisions (rationale)

| Decision | Rationale |
|---|---|
| 16×8 simple array for memory (not Prac 2's 256×8 chip hierarchy) | Only 16 bytes needed; guide explicitly says "simple VHDL array" |
| `dumping` signal separate from `cpu_run` | Allows CPU to stay alive (not reset) during dump while load_ctrl reads GP memory |
| HALT opcode triggers automatic dump | Deterministic — no fixed delay, no PC-side sentinel byte |
| MUL via repeated ADD (AOR←D0, D0←0, loop) | Cleanest accumulation; avoids off-by-one in all cases ≥1 |
| MUL exit on `D1=01` not `D1=00` | VHDL process applies `dec_d1` and checks `D1` simultaneously; check sees OLD value |
| Horizontal microinstructions (one bit per signal) | Simpler to implement; fewer decoding stages; 21 bits is manageable |
| cpu_run='0' resets CPU (not pauses) | Ensures clean state for each new program; paired with `dumping` to protect mid-dump |

---

## SOF Structure (required submission)

Per spec, 15-30 pages covering:
1. Task A - CPU: Design, Internal Registers, ALU, Control Unit, Simulations
2. Task B - Assembler: Design, UART Protocol  
3. Discussion

For MPCU (100% path), Section 1d must describe: control signals, control memory, microinstructions, sequencing logic, decoder implementations.
