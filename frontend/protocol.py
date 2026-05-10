"""
protocol.py  --  EAS410 Practical 3  PC-side FPGA protocol.

FPGA communication protocol:
  LOAD:  send [N, b0, b1, ..., bN-1]  (N = instruction count, 0-8)
         FPGA loads prog mem, CPU starts automatically.
         CPU hits HALT → FPGA auto-sends 8 GP memory bytes.
  DUMP:  send [0xFF]  ->  receive 8 bytes (manual debug trigger)
"""

from __future__ import annotations
from typing import Optional
from serial_handler import SerialHandler

DUMP_TRIGGER  = 0xFF
GP_MEM_SIZE   = 8
BYTE_TIMEOUT  = 2.0   # seconds -- CPU may need time to execute


def send_program(handler: SerialHandler, instructions: list[int]) -> bool:
    """Send N followed by N instruction bytes to the FPGA."""
    n = len(instructions)
    if n > 8:
        raise ValueError(f"Max 8 instructions, got {n}")
    handler.clear_buffers()
    return handler.send_bytes([n] + [b & 0xFF for b in instructions])


def run_program(handler: SerialHandler, instructions: list[int]) -> Optional[list[int]]:
    """Send program and wait for automatic GP dump (triggered by CPU HALT)."""
    if not send_program(handler, instructions):
        return None
    return _recv_dump(handler)


def request_dump(handler: SerialHandler) -> Optional[list[int]]:
    """Manual dump trigger via 0xFF (debug use / Phase 1)."""
    handler.clear_buffers()
    if not handler.send_bytes([DUMP_TRIGGER]):
        return None
    return _recv_dump(handler)


def _recv_dump(handler: SerialHandler) -> Optional[list[int]]:
    """Receive 8 GP memory bytes from FPGA."""
    result = []
    for i in range(GP_MEM_SIZE):
        b = handler.receive_byte(timeout_override=BYTE_TIMEOUT)
        if b is None:
            print(f"  TIMEOUT on GP byte [{i}]")
            return None
        result.append(b)
    return result


def display_memory(mem: list[int]) -> None:
    """Pretty-print GP memory contents."""
    print("  GP Memory  [logical addr : hex  (decimal)]")
    print("  " + "-" * 38)
    for i, b in enumerate(mem):
        print(f"    [{i}]   0x{b:02X}   ({b})")
