#!/usr/bin/env python3
# The RISC-V specification judges GuestRV: sail-riscv 0.12 (the Sail model, configured by sail-rv64i.json to rv64i
# with Zicsr and Zifencei) and Spike (--isa=rv64i_zicsr_zifencei) run every hart of a `spec` case file.
#
#   guestrv_isa_check.py <cases.bin> <gold-dir> <work-dir> <sail_riscv_sim> <spike> <sail-config-override>
#
# Each hart becomes an ELF. Machine mode grants user mode the guest window and nothing else (one NAPOT PMP region),
# loads x1..x31, and enters the window in user mode with mret. The hart's first trap goes to a handler that saves
# x0..x31, mepc and mcause after the window and stops through tohost. The signature (the window and the saved
# words) must equal GuestRV's state at its trap: every register and memory word, pc as mepc, cause as mcause.
#
# The spec lets the execution environment either perform a misaligned load or store or trap on it. GuestRV performs
# it, as sail is configured to; this Spike build traps (mcause 4 or 6) with no option to do otherwise, so a hart that
# Spike stops that way is judged by sail alone and counted. Prints ISA_PASS or ISA_FAIL.
import os
import struct
import subprocess
import sys

cases, goldDirectory, work, sail, spike, sailConfig = sys.argv[1:7]
quiet = len(sys.argv) > 7 and sys.argv[7] == "quiet"
data = open(cases, "rb").read()
magic, harts, memWords = struct.unpack_from("<3Q", data)
prefix = (
    "gold-" if os.path.exists(f"{goldDirectory}/gold-state.bin") else ""
)  # or a path's state.bin dump
stateBytes = open(f"{goldDirectory}/{prefix}state.bin", "rb").read()
memBytes = open(f"{goldDirectory}/{prefix}mem.bin", "rb").read()
os.makedirs(work, exist_ok=True)

LINKER = """ENTRY(_start)
SECTIONS {
  . = 0x80000000;
  .text.init : { *(.text.init) }
  .data.registers : { *(.data.registers) }
  . = ALIGN(0x1000);
  .tohost : { *(.tohost) }
  . = 0x%x;
  .guest : { *(.guest) }
}
"""


def assembly(hart):
    record = struct.unpack_from("<64Q", data, 24 + hart * 512)
    guestBase, memBase = record[36], record[38]
    window = struct.unpack_from(f"<{memWords}I", data, 24 + harts * 512 + memBase * 4)
    size = memWords * 4
    napot = (guestBase >> 2) | (size // 8 - 1)
    lines = [
        '.section .text.init, "ax"',
        ".global _start",
        "_start:",
        "la t0, handler",
        "csrw mtvec, t0",
        f"li t0, {napot:#x}",
        "csrw pmpaddr0, t0",
        "li t0, 0x1f",
        "csrw pmpcfg0, t0",
        f"li t0, {record[32]:#x}",
        "csrw mepc, t0",
        "li t0, 0x1800",
        "csrc mstatus, t0",
        "li t0, 0x200000000",
        "csrs mstatus, t0",  # UXL = 64; sail resets it to 0
        "la x31, initialRegisters",
    ]
    lines += [f"ld x{reg}, {reg * 8}(x31)" for reg in range(1, 31)]
    lines += [
        "ld x31, 248(x31)",
        "mret",
        ".balign 4",
        "handler:",
        "csrw mscratch, x31",
        "la x31, savedRegisters",
    ]
    lines += [f"sd x{reg}, {reg * 8}(x31)" for reg in range(1, 31)]
    lines += [
        "csrr x1, mscratch",
        "sd x1, 248(x31)",
        "csrr x1, mepc",
        "sd x1, 256(x31)",
        "csrr x1, mcause",
        "sd x1, 264(x31)",
        "la x1, tohost",
        "li x2, 1",
        "sd x2, 0(x1)",
        "1: j 1b",
        '.section .data.registers, "aw"',
        ".balign 8",
        "initialRegisters:",
    ]
    lines += [f".dword {record[reg]:#x}" for reg in range(32)]
    lines += [
        '.section .tohost, "aw"',
        ".balign 8",
        ".global tohost",
        "tohost: .dword 0",
        ".global fromhost",
        "fromhost: .dword 0",
        '.section .guest, "awx"',
        ".global begin_signature",
        "begin_signature:",
        "guestWindow:",
    ]
    lines += [f".word {word:#x}" for word in window]
    lines += ["savedRegisters:", ".zero 272", ".global end_signature", "end_signature:"]
    return "\n".join(lines) + "\n", guestBase


def signature(path):
    return [int(line, 16) for line in open(path).read().split()]


failures = 0
spikeMisaligned = 0
causes = {}
for hart in range(harts):
    source, guestBase = assembly(hart)
    stem = f"{work}/hart{hart}"
    open(f"{stem}.S", "w").write(source)
    open(f"{stem}.ld", "w").write(LINKER % guestBase)
    subprocess.run(
        [
            "clang",
            "--target=riscv64",
            "-march=rv64i_zicsr",
            "-mabi=lp64",
            "-nostdlib",
            "-static",
            "-fuse-ld=lld",
            "-mno-relax",
            f"-Wl,-T,{stem}.ld",
            "-o",
            f"{stem}.elf",
            f"{stem}.S",
        ],
        check=True,
    )
    record = struct.unpack_from("<64Q", stateBytes, hart * 512)
    if record[33] == 0:
        print(
            f"hart {hart}: GuestRV ran to its budget without a trap, so it is not comparable"
        )
        failures += 1
        continue
    causes[record[39]] = causes.get(record[39], 0) + 1
    expected = list(struct.unpack_from(f"<{memWords}I", memBytes, hart * memWords * 4))
    for reg in range(
        32
    ):  # the handler saves x<reg> at reg * 8, so the x0 slot stays zero
        expected += [record[reg] & 0xFFFFFFFF, record[reg] >> 32]
    expected += [
        record[32] & 0xFFFFFFFF,
        record[32] >> 32,
        record[39],
        0,
    ]  # mepc, mcause
    runs = {
        "spike": [
            spike,
            "--isa=rv64i_zicsr_zifencei",
            f"+signature={stem}.spike.sig",
            "+signature-granularity=4",
            f"{stem}.elf",
        ],
        "sail": [
            sail,
            "--config-override",
            sailConfig,
            "--test-signature",
            f"{stem}.sail.sig",
            "--signature-granularity",
            "4",
            f"{stem}.elf",
        ],
    }
    for name, command in runs.items():
        subprocess.run(
            command,
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=120,
        )
        got = signature(f"{stem}.{name}.sig")
        if (
            name == "spike"
            and len(got) == len(expected)
            and got[memWords + 66] in (4, 6)
        ):
            spikeMisaligned += 1
            continue
        if got != expected:
            failures += 1
            first = next(
                (
                    i
                    for i in range(min(len(got), len(expected)))
                    if got[i] != expected[i]
                ),
                None,
            )
            where = (
                "length"
                if first is None
                else (
                    f"memory word {first}"
                    if first < memWords
                    else f"saved word {first - memWords}"
                )
            )
            if not quiet:
                print(f"hart {hart}: {name} differs from GuestRV at {where}")
print(
    f"{harts} harts against sail-riscv and Spike: {failures} differences; GuestRV traps by mcause "
    f"{dict(sorted(causes.items()))}; {spikeMisaligned} judged by sail alone (Spike traps misaligned data)"
)
print("ISA_PASS" if failures == 0 else "ISA_FAIL")
sys.exit(0 if failures == 0 else 1)
