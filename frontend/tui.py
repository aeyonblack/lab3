"""
tui.py — EAS 410 Practical 3: CPU & Assembler

Commands:
  RUN  <file.asm>      Assemble a source file, execute, display GP mem
  RUN  <b0> <b1> ...   Send instruction bytes directly
                       (hex e.g. 0x95, or decimal; max 8 bytes incl. HALT)
  LOAD <b0> <b1> ...   Send instruction bytes without waiting for result
  DUMP                 Request GP memory dump (debug, sends 0xFF)
  TEST                 Run automated hardware tests
  p <port>             Change COM port
  help / q

Protocol (PC → FPGA):
  byte 0     N         Number of instruction bytes to follow (0–8)
  bytes 1…N  instr     Instruction bytes written to prog mem [0..N-1]
  byte 0xFF  trigger   Request GP memory dump

Protocol (FPGA → PC):
  8 bytes    mem[8..15]  General-purpose memory contents (logical 0–7)
"""

from __future__ import annotations

import argparse
import os
import shlex
import sys
from typing import Optional

from serial_handler import SerialHandler
from protocol import send_program, run_program, request_dump, display_memory
from assembler import AssemblerError, assemble_file, assemble_lines, format_program

# ── ANSI ────────────────────────────────────────────────────
GREEN  = "\033[92m"
RED    = "\033[91m"
CYAN   = "\033[96m"
DIM    = "\033[90m"
BOLD   = "\033[1m"
RESET  = "\033[0m"

if sys.platform == "win32":
    os.system("")


def cmd_run(handler: SerialHandler, parts: list[str]) -> None:
    """RUN <file.asm> or RUN <b0> <b1> ...  — execute and display GP mem."""
    if len(parts) < 2:
        print(f"  {RED}Usage: RUN <file.asm> OR RUN <byte0> [byte1 ...byte7]{RESET}")
        return

    if len(parts) >= 2 and " ".join(parts[1:]).lower().endswith(".asm"):
        asm_path = " ".join(parts[1:])
        try:
            raw_bytes = assemble_file(asm_path)
        except AssemblerError as exc:
            print(f"  {RED}Assembler error: {exc}{RESET}")
            return
        print(f"  {DIM}Assembled {asm_path} → {format_program(raw_bytes)}{RESET}")
    else:
        try:
            raw_bytes = [int(p, 0) for p in parts[1:]]
        except ValueError:
            print(f"  {RED}Invalid byte value — use hex (0x95), decimal, or RUN <file.asm>{RESET}")
            return
        if len(raw_bytes) > 8:
            print(f"  {RED}Max 8 instruction bytes{RESET}")
            return
        if any(not 0 <= b <= 255 for b in raw_bytes):
            print(f"  {RED}Instruction bytes must be 0..255{RESET}")
            return

    print(f"  {DIM}Sending {len(raw_bytes)} bytes → FPGA, waiting for CPU to halt...{RESET}")
    mem = run_program(handler, raw_bytes)
    if mem is None:
        print(f"  {RED}No response — did the program include a HALT (0x70)?{RESET}")
        return
    print()
    display_memory(mem)
    print()


def cmd_load(handler: SerialHandler, parts: list[str]) -> None:
    """LOAD <b0> <b1> ...  — send instruction bytes to FPGA prog mem."""

    if len(parts) < 2:
        print(f"  {RED}Usage: LOAD <byte0> [byte1 ...byte7]  (max 8){RESET}")
        return
    try:
        raw_bytes = [int(p, 0) for p in parts[1:]]
    except ValueError:
        print(f"  {RED}Invalid byte value{RESET}")
        return
    if len(raw_bytes) > 8:
        print(f"  {RED}Max 8 instruction bytes{RESET}")
        return

    print(f"  {DIM}Sending N={len(raw_bytes)} + bytes → FPGA...{RESET}", end="", flush=True)
    if send_program(handler, raw_bytes):
        print(f"  {GREEN}OK{RESET}")
    else:
        print(f"\n  {RED}TX failed: {handler.last_error}{RESET}")


def cmd_dump(handler: SerialHandler) -> None:
    """DUMP — request GP memory contents from FPGA and display."""
    print(f"  {DIM}Requesting GP memory dump...{RESET}")
    mem = request_dump(handler)
    if mem is None:
        print(f"  {RED}No response from FPGA (timeout){RESET}")
        return
    print()
    display_memory(mem)
    print()


def cmd_test(handler: SerialHandler) -> None:
    """TEST — Phase 1 through Phase 6 automated hardware tests."""
    print(f"\n  {BOLD}=== Automated Hardware Tests ==={RESET}\n")
    passed = 0
    total  = 0

    def check_asm(label: str, source: list[str], expected: list[int]) -> bool:
        nonlocal passed, total
        total += 1
        try:
            got = assemble_lines(source)
        except AssemblerError as exc:
            print(f"  {RED}FAIL{RESET}  {label}")
            print(f"         assembler error: {exc}")
            return False

        ok = (got == expected)
        verdict = f"{GREEN}PASS{RESET}" if ok else f"{RED}FAIL{RESET}"
        print(f"  {verdict}  {label}")
        if not ok:
            print(f"         got      {format_program(got)}")
            print(f"         expected {format_program(expected)}")
        if ok:
            passed += 1
        return ok

    def check(label: str, mem: list[int], expected: dict[int, int]) -> bool:
        nonlocal passed, total
        total += 1
        ok = all(mem[i] == value for i, value in expected.items())
        verdict = f"{GREEN}PASS{RESET}" if ok else f"{RED}FAIL{RESET}"
        print(f"  {verdict}  {label}")
        if not ok:
            for i, e in expected.items():
                g = mem[i]
                if g != e:
                    print(f"         [{i}] got 0x{g:02X}  expected 0x{e:02X}")
        if ok:
            passed += 1
        return ok

    # ── Phase 1A: manual dump — test UART chain only ─────────
    print(f"  {CYAN}Phase 1A{RESET}  Manual 0xFF dump → verify 8 bytes received")
    mem = request_dump(handler)
    if mem is None:
        print(f"  {RED}No response (FPGA not running?){RESET}"); return
    total += 1; passed += 1
    print(f"  {GREEN}PASS{RESET}  Received 8 bytes: {[hex(b) for b in mem]}")

    # ── Phase 2A: LDA $5 / STA 0 / HALT → mem[0]=5 ──────────
    # LDA $5 : mode=1, op=001, operand=5 → 0x95
    # STA  0 : mode=0, op=010, operand=0 → 0x20
    # HALT   : mode=0, op=111, operand=0 → 0x70
    print(f"\n  {CYAN}Phase 2A{RESET}  LDA $5 / STA 0 / HALT → GP[0]=5")
    prog_a = [0x95, 0x20, 0x70]
    print(f"  {DIM}Program: {[hex(b) for b in prog_a]}{RESET}")
    mem = run_program(handler, prog_a)
    if mem is None:
        print(f"  {RED}No response (CPU timeout?){RESET}"); return
    display_memory(mem)
    exp_a = {0: 5}
    check("GP[0]=5 (LDA literal + STA working)", mem, exp_a)

    # ── Phase 2B: LDA $3 / STA 0 / LDA $7 / STA 1 / HALT ────
    # LDA $3 → 0x93   STA 0 → 0x20
    # LDA $7 → 0x97   STA 1 → 0x21
    print(f"\n  {CYAN}Phase 2B{RESET}  LDA $3/STA 0/LDA $7/STA 1/HALT → GP[0]=3, GP[1]=7")
    prog_b = [0x93, 0x20, 0x97, 0x21, 0x70]
    print(f"  {DIM}Program: {[hex(b) for b in prog_b]}{RESET}")
    mem = run_program(handler, prog_b)
    if mem is None:
        print(f"  {RED}No response{RESET}"); return
    display_memory(mem)
    exp_b = {0: 3, 1: 7}
    check("GP[0]=3, GP[1]=7 (multi-instruction + LDA abs path)", mem, exp_b)

    # ── Phase 3A: ADD absolute ───────────────────────────────
    print(f"\n  {CYAN}Phase 3A{RESET}  LDA $5 / STA 0 / ADD 0 / STA 1 / HALT → GP[0]=5, GP[1]=10")
    prog_c = [0x95, 0x20, 0x30, 0x21, 0x70]
    print(f"  {DIM}Program: {[hex(b) for b in prog_c]}{RESET}")
    mem = run_program(handler, prog_c)
    if mem is None:
        print(f"  {RED}No response{RESET}"); return
    display_memory(mem)
    exp_c = {0: 5, 1: 10}
    check("ADD absolute: D0=5+mem[0]=10, stored in GP[1]", mem, exp_c)

    # ── Phase 3B: ADD literal ────────────────────────────────
    print(f"\n  {CYAN}Phase 3B{RESET}  LDA $5 / ADD $3 / STA 0 / HALT → GP[0]=8")
    prog_d = [0x95, 0xB3, 0x20, 0x70]
    print(f"  {DIM}Program: {[hex(b) for b in prog_d]}{RESET}")
    mem = run_program(handler, prog_d)
    if mem is None:
        print(f"  {RED}No response{RESET}"); return
    display_memory(mem)
    exp_d = {0: 8}
    check("ADD literal: D0=5+3=8, stored in GP[0]", mem, exp_d)

    # ── Phase 3C: SUB absolute ───────────────────────────────
    print(f"\n  {CYAN}Phase 3C{RESET}  LDA $10 / STA 0 / SUB 0 / STA 1 / HALT → GP[0]=10, GP[1]=0")
    prog_e = [0x9A, 0x20, 0x40, 0x21, 0x70]
    print(f"  {DIM}Program: {[hex(b) for b in prog_e]}{RESET}")
    mem = run_program(handler, prog_e)
    if mem is None:
        print(f"  {RED}No response{RESET}"); return
    display_memory(mem)
    exp_e = {0: 10, 1: 0}
    check("SUB absolute: D0=10-mem[0]=0, stored in GP[1]", mem, exp_e)

    # ── Phase 3D: SUB literal ────────────────────────────────
    print(f"\n  {CYAN}Phase 3D{RESET}  LDA $10 / SUB $4 / STA 0 / HALT → GP[0]=6")
    prog_f = [0x9A, 0xC4, 0x20, 0x70]
    print(f"  {DIM}Program: {[hex(b) for b in prog_f]}{RESET}")
    mem = run_program(handler, prog_f)
    if mem is None:
        print(f"  {RED}No response{RESET}"); return
    display_memory(mem)
    exp_f = {0: 6}
    check("SUB literal: D0=10-4=6, stored in GP[0]", mem, exp_f)

    # ── Phase 4A: MUL absolute ───────────────────────────────
    print(f"\n  {CYAN}Phase 4A{RESET}  LDA $3 / ADD $2 / STA 0 / MUL 0 / STA 1 / HALT → GP[0]=5, GP[1]=25")
    prog_g = [0x93, 0xB2, 0x20, 0x50, 0x21, 0x70]
    print(f"  {DIM}Program: {[hex(b) for b in prog_g]}{RESET}")
    mem = run_program(handler, prog_g)
    if mem is None:
        print(f"  {RED}No response{RESET}"); return
    display_memory(mem)
    exp_g = {0: 5, 1: 25}
    check("MUL absolute: D0=5*mem[0]=25, stored in GP[1]", mem, exp_g)

    # ── Phase 4B: MUL literal ────────────────────────────────
    print(f"\n  {CYAN}Phase 4B{RESET}  LDA $4 / MUL $3 / STA 0 / HALT → GP[0]=12")
    prog_h = [0x94, 0xD3, 0x20, 0x70]
    print(f"  {DIM}Program: {[hex(b) for b in prog_h]}{RESET}")
    mem = run_program(handler, prog_h)
    if mem is None:
        print(f"  {RED}No response{RESET}"); return
    display_memory(mem)
    exp_h = {0: 12}
    check("MUL literal: D0=4*3=12, stored in GP[0]", mem, exp_h)

    # ── Phase 5A: BRA skip ───────────────────────────────────
    print(f"\n  {CYAN}Phase 5A{RESET}  LDA $5 / BRA 4 / STA 0 / LDA $9 / STA 1 / HALT → GP[1]=5")
    prog_i = [0x95, 0x64, 0x20, 0x99, 0x21, 0x70]
    print(f"  {DIM}Program: {[hex(b) for b in prog_i]}{RESET}")
    mem = run_program(handler, prog_i)
    if mem is None:
        print(f"  {RED}No response{RESET}"); return
    display_memory(mem)
    exp_i = {1: 5}
    check("BRA skip: branch to instruction 4 skips STA 0 and LDA $9", mem, exp_i)

    # ── Phase 5B: BRA over arithmetic ────────────────────────
    print(f"\n  {CYAN}Phase 5B{RESET}  LDA $2 / BRA 4 / ADD $9 / STA 1 / STA 0 / HALT → GP[0]=2")
    prog_j = [0x92, 0x64, 0xB9, 0x21, 0x20, 0x70]
    print(f"  {DIM}Program: {[hex(b) for b in prog_j]}{RESET}")
    mem = run_program(handler, prog_j)
    if mem is None:
        print(f"  {RED}No response{RESET}"); return
    display_memory(mem)
    exp_j = {0: 2}
    check("BRA skip arithmetic: branch to instruction 4 preserves D0=2", mem, exp_j)

    # ── Phase 6: Assembler encoding ──────────────────────────
    print(f"\n  {CYAN}Phase 6A{RESET}  Assemble guide-style program with comments")
    check_asm(
        "Assembler encodes literals, absolute operands, comments, and explicit HALT",
        [
            "; square the result of 3 + 2",
            "LDA $3",
            "ADD $2",
            "STA 0",
            "MUL 0",
            "STA 1",
            "HALT",
        ],
        [0x93, 0xB2, 0x20, 0x50, 0x21, 0x70],
    )

    print(f"\n  {CYAN}Phase 6B{RESET}  Auto-append HALT")
    check_asm(
        "Assembler appends HALT when the source omits it",
        [
            "LDA $5",
            "SUB $4",
            "STA 0",
        ],
        [0x95, 0xC4, 0x20, 0x70],
    )

    # ── Summary ───────────────────────────────────────────────
    colour  = GREEN if passed == total else RED
    verdict = "ALL PASSED" if passed == total else "SOME FAILED"
    print(f"\n  {colour}{passed}/{total} — {verdict}{RESET}\n")


# ── Help ─────────────────────────────────────────────────────

HELP = f"""
  {BOLD}Commands:{RESET}
    {CYAN}RUN  <file.asm>{RESET}        Assemble file, execute, display GP mem
    {CYAN}RUN  <b0> [b1 ...b7]{RESET}   Send raw instruction bytes directly
    {CYAN}LOAD <b0> [b1 ...b7]{RESET}   Send bytes to FPGA without waiting for result
    {CYAN}DUMP                 {RESET}   Manual GP memory dump (debug, sends 0xFF)
    {CYAN}TEST                 {RESET}   Run automated hardware tests
    {CYAN}p <port>             {RESET}   Change COM port  (e.g. p COM8)
    {CYAN}q                    {RESET}   Quit

  {DIM}Instruction encoding: 0xMOO  M=mode(1=lit) OO=opcode operand
  LDA=1 STA=2 ADD=3 SUB=4 MUL=5 BRA=6 HALT=7
  Example: LDA $5 / STA 0 / HALT  →  RUN 0x95 0x20 0x70{RESET}
"""


# ── REPL ─────────────────────────────────────────────────────

def repl(handler: SerialHandler, port: str) -> None:
    conn = f"{GREEN}connected{RESET}" if handler.is_connected() else f"{RED}disconnected{RESET}"
    print(f"\n{BOLD}EAS410 Practical 3  —  CPU & Assembler{RESET}  [{port or 'no port'} — {conn}]")
    print(HELP)

    while True:
        try:
            raw = input(f"{CYAN}>{RESET} ").strip()
        except (KeyboardInterrupt, EOFError):
            break

        if not raw:
            continue

        try:
            parts = shlex.split(raw, posix=False)
        except ValueError as exc:
            print(f"  {RED}Invalid command: {exc}{RESET}")
            continue
        cmd   = parts[0].upper()

        if cmd in ("Q", "QUIT", "EXIT"):
            break
        elif cmd == "HELP":
            print(HELP)
        elif cmd == "P" and len(parts) >= 2:
            port = parts[1].upper()
            handler.disconnect()
            if handler.connect(port):
                print(f"  {GREEN}Connected to {port}{RESET}")
            else:
                print(f"  {RED}{handler.last_error}{RESET}")
        elif not handler.is_connected():
            print(f"  {RED}Not connected — use: p <port>{RESET}")
        elif cmd == "RUN":
            cmd_run(handler, parts)
        elif cmd == "LOAD":
            cmd_load(handler, parts)
        elif cmd == "DUMP":
            cmd_dump(handler)
        elif cmd == "TEST":
            cmd_test(handler)
        else:
            print(f"  {RED}Unknown command '{raw}'.  Type 'help'.{RESET}")


# ── Entry ────────────────────────────────────────────────────

def main() -> None:
    parser = argparse.ArgumentParser(description="EAS410 Practical 3 TUI")
    parser.add_argument("--port", "-p", default="COM8")
    parser.add_argument("--baud", "-b", type=int, default=115200)
    args = parser.parse_args()

    handler = SerialHandler(baudrate=args.baud)
    port    = args.port

    if port:
        if handler.connect(port):
            print(f"{GREEN}Connected to {port}{RESET}")
        else:
            print(f"{RED}{handler.last_error}{RESET}")

    try:
        repl(handler, port)
    finally:
        handler.disconnect()
        print(f"{DIM}Bye.{RESET}")


if __name__ == "__main__":
    main()
