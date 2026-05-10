# EAS410 Practical 3 - CPU and Assembler

This project implements a small CPU on the DE0-Nano-SoC FPGA and a Python PC application that sends programs to it over UART.

The practical has two main parts:

- **Task A:** FPGA CPU with a microprogrammed control unit.
- **Task B:** PC-side assembler that converts `.asm` text programs into instruction bytes.

The tested flow is:

1. Write an assembly program on the PC.
2. Assemble it into 8-bit instruction bytes.
3. Send the bytes to the FPGA over UART.
4. Store the bytes in FPGA memory.
5. Run the CPU.
6. Stop on `HALT`.
7. Send the general-purpose memory contents back to the PC.

The current hardware test suite passes all implemented phases: UART, load/store, add/subtract, multiply, branch, and assembler encoding.

---

## Repository Layout

```text
lab3.qsf                 Quartus project settings and FPGA pin assignments
lab3.qpf                 Quartus project file
lab3.vhd                 Top-level FPGA design
cpu.vhd                  Microprogrammed CPU
alu.vhd                  Add/subtract ALU
memory.vhd               16-byte memory
load_ctrl.vhd            UART program loader and memory dump controller
baud_gen.vhd             UART baud tick generator
uart_rx.vhd              UART receiver
uart_tx.vhd              UART transmitter
HANDOFF.md               Detailed development handoff notes

frontend/
  tui.py                 Interactive PC test tool
  assembler.py           Assembly parser and encoder
  protocol.py            PC-to-FPGA protocol helpers
  serial_handler.py      Serial port wrapper
  examples/
    guide_square.asm     Example program: computes 25
    branch_skip.asm      Example program: tests BRA
```

---

## Core Architecture

The system has two sides:

- **PC side:** Python application and assembler.
- **FPGA side:** UART, memory, load controller, and CPU.

The high-level data path is:

```text
.asm file
   |
   v
Python assembler
   |
   v
Instruction bytes
   |
   v
UART
   |
   v
FPGA load controller
   |
   v
Program memory
   |
   v
CPU executes program
   |
   v
General-purpose memory dump
   |
   v
Python TUI displays result
```

The FPGA has one shared memory. During loading, `load_ctrl.vhd` owns the memory bus and writes instructions. During execution, `cpu.vhd` owns the memory bus and reads/writes data. During the final dump, `load_ctrl.vhd` owns the bus again and sends memory contents back to the PC.

This bus ownership is handled in `lab3.vhd`.

---

## Memory Layout

Memory is only 16 bytes.

```text
Physical address 0-7    Program memory
Physical address 8-15   General-purpose memory
```

Assembly programs use **logical data addresses** `0` to `7`.

The CPU converts those to physical memory addresses by adding 8:

```text
Logical address 0 -> Physical address 8
Logical address 1 -> Physical address 9
Logical address 7 -> Physical address 15
```

Example:

```asm
STA 0
```

This stores `D0` into logical address `0`, which is physical memory address `8`.

When the PC shows this:

```text
[0] 0x05 (5)
```

that means logical GP memory address `0` contains decimal value `5`.

---

## CPU Registers

The CPU has these internal registers:

| Register | Width | Purpose |
|---|---:|---|
| `PC` | 4-bit | Program counter. Points to the next instruction in program memory. |
| `IR` | 8-bit | Instruction register. Holds the current instruction. |
| `MAR` | 4-bit | Memory address register. Holds the memory address being accessed. |
| `MBR` | 8-bit | Memory buffer register. Holds data read from or written to memory. |
| `D0` | 8-bit | Main data register / accumulator. Most operations use this. |
| `D1` | 8-bit | Helper register used by multiplication. |
| `AOR` | 8-bit | ALU operand register. Holds the second ALU input. |
| `CAR` | 6-bit | Control address register. Points to the current microinstruction. |

The LEDs show the current/last `CAR` value. After a program finishes, the LEDs latch the last value so it remains visible for the demo.

For `HALT`, the final CAR value is normally decimal `37`, which is hex `0x25`.

---

## Instruction Format

Each instruction is one byte.

```text
Bit 7     Mode bit
Bits 6-4  Opcode
Bits 3-0  Operand
```

Mode bit:

```text
0 = absolute addressing
1 = literal addressing
```

Absolute addressing means the operand is a memory address.

Literal addressing means the operand is an immediate number.

Example absolute:

```asm
ADD 0
```

This means:

```text
D0 = D0 + memory[logical address 0]
```

Example literal:

```asm
ADD $3
```

This means:

```text
D0 = D0 + 3
```

The `$` symbol means "literal value".

---

## Instruction Set

| Instruction | Meaning | Absolute Example | Literal Example |
|---|---|---|---|
| `LDA` | Load into `D0` | `LDA 0` means `D0 = mem[0]` | `LDA $5` means `D0 = 5` |
| `STA` | Store `D0` into memory | `STA 0` means `mem[0] = D0` | Not supported |
| `ADD` | Add to `D0` | `ADD 0` means `D0 = D0 + mem[0]` | `ADD $3` means `D0 = D0 + 3` |
| `SUB` | Subtract from `D0` | `SUB 0` means `D0 = D0 - mem[0]` | `SUB $4` means `D0 = D0 - 4` |
| `MUL` | Multiply `D0` | `MUL 0` means `D0 = D0 * mem[0]` | `MUL $3` means `D0 = D0 * 3` |
| `BRA` | Branch to program address | `BRA 4` means `PC = 4` | Literal mode not needed |
| `HALT` | Stop execution | `HALT` | No operand |

Important limits:

- Program length is max 8 instructions including `HALT`.
- Logical data addresses are `0` to `7`.
- Literal values are `0` to `15`.
- Demo arithmetic should stay in the range `0` to `255`.
- `MUL` by zero is not supported by the current repeated-add implementation.

---

## Instruction Encodings

The assembler handles this automatically, but these are useful for manual testing.

| Assembly | Byte |
|---|---:|
| `LDA $5` | `0x95` |
| `LDA 0` | `0x10` |
| `STA 0` | `0x20` |
| `ADD $3` | `0xB3` |
| `ADD 0` | `0x30` |
| `SUB $4` | `0xC4` |
| `SUB 0` | `0x40` |
| `MUL $3` | `0xD3` |
| `MUL 0` | `0x50` |
| `BRA 4` | `0x64` |
| `HALT` | `0x70` |

General encoding formula:

```text
instruction_byte = mode_bit bit7 + opcode bits6..4 + operand bits3..0
```

Example:

```asm
LDA $5
```

Mode is literal, so bit 7 is `1`.

Opcode for `LDA` is `001`.

Operand is `5`, which is `0101`.

So the full byte is:

```text
1 001 0101 = 1001 0101 = 0x95
```

---

## Microprogrammed Control Unit

The CPU uses a microprogrammed control unit.

This means each CPU instruction is broken into smaller steps called **micro-operations**.

For example, an absolute `ADD 0` is roughly:

```text
MAR = physical address from IR
MBR = memory[MAR]
AOR = MBR
D0 = D0 + AOR
return to fetch
```

These micro-operations are stored in a control memory inside `cpu.vhd`.

The `CAR` register points to the current microinstruction. Each microinstruction controls signals like:

- load `MAR`
- load `MBR`
- load `IR`
- increment `PC`
- write memory
- load `D0`
- load `AOR`
- choose ALU add/subtract
- branch back to fetch
- halt

This was chosen because it is easier to explain and extend than a large hardwired control unit. It also follows the 100% practical path.

---

## How Fetch Works

Every instruction starts with the same fetch cycle:

```text
MAR = PC
MBR = memory[MAR]
IR = MBR
PC = PC + 1
decode IR and jump to the correct microprogram
```

After the instruction finishes, the microprogram returns to fetch and the next instruction runs.

`BRA` is special because it changes `PC`, so the next fetch happens from a different program address.

`HALT` is special because it stops the CPU and tells the load controller to dump GP memory back to the PC.

---

## How Multiplication Works

The ALU only supports addition and subtraction, so multiplication is done using repeated addition.

For:

```asm
LDA $4
MUL $3
```

The CPU does this internally:

```text
AOR = original D0 = 4
D0 = 0
D1 = multiplier = 3

loop:
  D0 = D0 + AOR
  D1 = D1 - 1
  repeat until D1 reaches 0
```

Final result:

```text
D0 = 12
```

The implementation checks for old `D1 = 1` before leaving the loop because VHDL signal updates happen after the clock edge.

---

## UART Protocol

The PC sends a program like this:

```text
[N] [instruction 0] [instruction 1] ... [instruction N-1]
```

Where:

```text
N = number of instruction bytes
```

Example:

```text
0x03 0x95 0x20 0x70
```

This means:

```text
Program has 3 instructions:
LDA $5
STA 0
HALT
```

After the CPU reaches `HALT`, the FPGA sends 8 bytes back:

```text
GP[0] GP[1] GP[2] GP[3] GP[4] GP[5] GP[6] GP[7]
```

Manual dump:

```text
PC sends 0xFF
FPGA sends GP[0..7]
```

---

## Running the TUI

From the repo root:

```powershell
cd C:\source\lab3\frontend
python tui.py --port COM5
```

Use the COM port that matches the FPGA UART adapter.

If the port is wrong, change it inside the TUI:

```text
p COM5
```

Main commands:

```text
TEST
RUN 0x95 0x20 0x70
RUN examples\guide_square.asm
DUMP
q
```

---

## Running the Full Test Suite

In the TUI:

```text
TEST
```

Expected final result:

```text
13/13 — ALL PASSED
```

The test suite checks:

- UART manual dump
- `LDA` literal
- `STA` absolute
- multi-instruction programs
- `ADD` absolute
- `ADD` literal
- `SUB` absolute
- `SUB` literal
- `MUL` absolute
- `MUL` literal
- `BRA` skip
- assembler encoding
- assembler auto-HALT

Some GP memory values from previous tests may remain. The tests only check the addresses that are important for that specific test.

---

## Running a Raw Byte Program

Example:

```text
RUN 0x95 0x20 0x70
```

This sends:

```asm
LDA $5
STA 0
HALT
```

Expected output:

```text
GP[0] = 5
```

Raw byte mode is useful if you want to test instruction encoding directly.

---

## What Is a `.asm` File?

A `.asm` file is a plain text file containing assembly instructions.

Example:

```asm
; This program stores 8 in GP[0]

LDA $5
ADD $3
STA 0
HALT
```

Rules:

- One instruction per line.
- Use `;` for comments.
- Blank lines are allowed.
- Use `$` for literal values.
- Do not use `$` for memory addresses.
- `HALT` can be omitted. The assembler will add it automatically.
- Max 8 instructions including the final `HALT`.

---

## Creating a Custom `.asm` Test

Create a file in `frontend/examples/`.

Example file:

```text
frontend/examples/my_test.asm
```

Example contents:

```asm
; Test subtraction

LDA $10
SUB $4
STA 0
HALT
```

Run it in the TUI:

```text
RUN examples\my_test.asm
```

Expected result:

```text
GP[0] = 6
```

---

## Useful Demo Programs

### Guide Square Example

File:

```text
frontend/examples/guide_square.asm
```

Source:

```asm
LDA $3
ADD $2
STA 0
MUL 0
STA 1
HALT
```

Meaning:

```text
D0 = 3
D0 = D0 + 2 = 5
GP[0] = 5
D0 = D0 * GP[0] = 25
GP[1] = 25
```

Run:

```text
RUN examples\guide_square.asm
```

Expected:

```text
GP[0] = 5
GP[1] = 25
```

### Branch Skip Example

File:

```text
frontend/examples/branch_skip.asm
```

Source:

```asm
LDA $5
BRA 4
STA 0
LDA $9
STA 1
HALT
```

Meaning:

```text
D0 = 5
BRA 4 jumps to instruction address 4
STA 0 is skipped
LDA $9 is skipped
STA 1 stores the original value 5
```

Expected:

```text
GP[1] = 5
```

---

## Design Choices

### Simple 16-byte Memory

The practical only needs 8 program bytes and 8 general-purpose bytes. A simple 16x8 memory is enough and easy to explain.

### Microprogrammed Control Unit

The MPCU path targets the full-mark design. It also makes the CPU easier to debug because each instruction has a clear sequence of micro-operations.

### Horizontal Microinstructions

Each control signal has its own bit in the microinstruction. This uses more bits, but the design is simpler because fewer decoders are needed.

### UART Auto-Dump on HALT

The PC does not need to guess when execution is complete. The CPU asserts `cpu_done` on `HALT`, and the FPGA automatically sends GP memory back.

### Latched LED CAR Display

The CPU runs too fast for humans to follow the LEDs during execution. The design latches the last CAR value so the final state remains visible after the program ends.

---

## Known Limits

- Program memory has only 8 instruction slots.
- Literal values are only 4 bits, so they must be `0` to `15`.
- Data memory addresses are only `0` to `7`.
- Arithmetic should stay between `0` and `255`.
- Overflow is not handled.
- Negative numbers are not handled.
- `MUL` by zero is not supported.
- Quartus timing reports should be reviewed before final submission because negative slack was observed during development.

---

## Demo Explanation Checklist

Be ready to explain:

- PC sends `[N, instruction bytes]` over UART.
- Program bytes are stored in physical memory addresses `0..7`.
- CPU fetches instructions using `PC`.
- `IR` holds the current instruction.
- Absolute data addresses are translated to physical addresses `8..15`.
- `D0` is the main accumulator.
- ALU only adds/subtracts.
- `MUL` uses repeated addition.
- `BRA` changes `PC`.
- `HALT` asserts `cpu_done`.
- `load_ctrl` sends GP memory back to the PC after `HALT`.
- LEDs show/latch the CPU `CAR`.
- The assembler converts human-readable `.asm` into instruction bytes.

---

## Quick Demo Flow

1. Program the FPGA with the latest `.sof`.
2. Open the TUI:

```powershell
cd C:\source\lab3\frontend
python tui.py --port COM5
```

3. Run the full tests:

```text
TEST
```

Expected:

```text
13/13 — ALL PASSED
```

4. Run the guide example:

```text
RUN examples\guide_square.asm
```

Expected:

```text
GP[0] = 5
GP[1] = 25
```

5. Create or edit a custom `.asm` file and run it with:

```text
RUN examples\your_file.asm
```

