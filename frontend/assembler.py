"""
assembler.py -- EAS410 Practical 3 assembler.

Converts a small assembly text file into the 8-bit instruction format used by
the FPGA CPU, then optionally runs it over UART.
"""

from __future__ import annotations

import argparse
from pathlib import Path
from typing import Iterable


OPCODES = {
    "LDA": 0b001,
    "STA": 0b010,
    "ADD": 0b011,
    "SUB": 0b100,
    "MUL": 0b101,
    "BRA": 0b110,
    "HALT": 0b111,
}

LITERAL_ALLOWED = {"LDA", "ADD", "SUB", "MUL"}
ABSOLUTE_ALLOWED = {"LDA", "STA", "ADD", "SUB", "MUL", "BRA", "HALT"}
NO_OPERAND = {"HALT"}
MAX_INSTRUCTIONS = 8


class AssemblerError(ValueError):
    """Raised when the assembly source cannot be encoded."""


def strip_comment(line: str) -> str:
    """Remove ';' comments and surrounding whitespace."""
    return line.split(";", 1)[0].strip()


def parse_int(text: str, *, line_no: int) -> int:
    """Parse decimal or 0x-prefixed integer operands."""
    try:
        return int(text, 0)
    except ValueError as exc:
        raise AssemblerError(f"Line {line_no}: invalid operand '{text}'") from exc


def encode_instruction(mnemonic: str, operand_text: str | None, *, line_no: int) -> int:
    """Encode one assembly instruction into one instruction byte."""
    op = mnemonic.upper()
    if op not in OPCODES:
        raise AssemblerError(f"Line {line_no}: unknown mnemonic '{mnemonic}'")

    if op in NO_OPERAND:
        if operand_text is not None:
            raise AssemblerError(f"Line {line_no}: {op} takes no operand")
        return OPCODES[op] << 4

    if operand_text is None:
        raise AssemblerError(f"Line {line_no}: {op} requires an operand")

    literal = operand_text.startswith("$")
    raw_operand = operand_text[1:] if literal else operand_text
    operand = parse_int(raw_operand, line_no=line_no)

    if literal and op not in LITERAL_ALLOWED:
        raise AssemblerError(f"Line {line_no}: {op} does not support literal operands")
    if not literal and op not in ABSOLUTE_ALLOWED:
        raise AssemblerError(f"Line {line_no}: {op} does not support absolute operands")

    if literal:
        if not 0 <= operand <= 15:
            raise AssemblerError(f"Line {line_no}: literal operand must be 0..15")
    else:
        if not 0 <= operand <= 7:
            raise AssemblerError(f"Line {line_no}: address operand must be 0..7")

    mode_bit = 1 if literal else 0
    return (mode_bit << 7) | (OPCODES[op] << 4) | (operand & 0x0F)


def assemble_lines(lines: Iterable[str], *, append_halt: bool = True) -> list[int]:
    """Assemble source lines into instruction bytes."""
    program: list[int] = []

    for line_no, raw_line in enumerate(lines, start=1):
        line = strip_comment(raw_line)
        if not line:
            continue

        parts = line.replace(",", " ").split()
        if len(parts) > 2:
            raise AssemblerError(f"Line {line_no}: expected 'MNEMONIC [operand]'")

        mnemonic = parts[0]
        operand = parts[1] if len(parts) == 2 else None
        program.append(encode_instruction(mnemonic, operand, line_no=line_no))

    if append_halt and (not program or program[-1] != (OPCODES["HALT"] << 4)):
        program.append(OPCODES["HALT"] << 4)

    if len(program) > MAX_INSTRUCTIONS:
        raise AssemblerError(
            f"Program has {len(program)} instructions; max is {MAX_INSTRUCTIONS} including HALT"
        )

    return program


def assemble_file(path: str | Path, *, append_halt: bool = True) -> list[int]:
    """Read and assemble an assembly source file."""
    source_path = Path(path)
    try:
        lines = source_path.read_text().splitlines()
    except OSError as exc:
        raise AssemblerError(f"Could not read '{source_path}': {exc}") from exc
    return assemble_lines(lines, append_halt=append_halt)


def format_program(program: list[int]) -> str:
    """Return a compact hex representation for display."""
    return " ".join(f"0x{byte:02X}" for byte in program)


def main() -> None:
    parser = argparse.ArgumentParser(description="Assemble and run an EAS410 Practical 3 program")
    parser.add_argument("file", help="Assembly source file")
    parser.add_argument("--port", "-p", default="COM8")
    parser.add_argument("--baud", "-b", type=int, default=115200)
    parser.add_argument("--no-run", action="store_true", help="Only assemble; do not send to FPGA")
    args = parser.parse_args()

    try:
        program = assemble_file(args.file)
    except AssemblerError as exc:
        raise SystemExit(f"Assembler error: {exc}") from exc

    print(f"Program: {format_program(program)}")
    if args.no_run:
        return

    from protocol import display_memory, run_program
    from serial_handler import SerialHandler

    handler = SerialHandler(baudrate=args.baud)
    if not handler.connect(args.port):
        raise SystemExit(handler.last_error)

    try:
        mem = run_program(handler, program)
        if mem is None:
            raise SystemExit("No response from FPGA")
        display_memory(mem)
    finally:
        handler.disconnect()


if __name__ == "__main__":
    main()
