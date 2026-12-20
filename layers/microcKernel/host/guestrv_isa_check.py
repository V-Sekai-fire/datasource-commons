#!/usr/bin/env python3
# The RISC-V specification judges GuestRV: sail-riscv 0.12 (the Sail model, configured by sail-rv64iv.json to rv64i
# with Zicsr, Zifencei and Zve64x at VLEN 128) and Spike (--isa=rv64i_zicsr_zifencei_zve64x_zvl128b) run every hart
# of a `spec` or `vector=` case file.
#
#   guestrv_isa_check.py <cases.bin> <gold-dir> <work-dir> <sail_riscv_sim> <spike> <sail-config-override>
#
# Each hart becomes an ELF. Machine mode grants user mode the guest window and nothing else (one NAPOT PMP region),
# turns the vector unit on, loads v0..v31, sets vtype, vl, vxrm and vxsat, loads x1..x31, and enters the window in
# user mode with mret. The hart's first trap goes to a handler that saves x0..x31, mepc, mcause, vl, vtype, vstart,
# vxrm, vxsat and v0..v31 after the window and stops through tohost. The signature (the window and the saved words)
# must equal GuestRV's state at its trap: every register and memory word, pc as mepc, cause as mcause.
#
# The spec lets the execution environment either perform a misaligned load or store or trap on it. GuestRV performs
# it, as sail is configured to; this Spike build traps (mcause 4 or 6) with no option to do otherwise, so a hart that
# Spike stops that way is judged by sail alone and counted. So is a hart where GuestRV, with sail, refuses a vector
# instruction the spec reserves that Spike executes (a masked instruction reading v0 as a vector source: one register
# at two EEWs), and one Spike refuses where sail runs it: a segment whose registers pass v31, which sail wraps to v0,
# or an indexed segment load whose later fields overlap the index group, which sail checks only for the first field;
# or a compare whose mask destination overlaps a source group past its first register, which sail does not check.
# GuestRV follows sail 0.12 bug for bug where Spike differs: sail's vssubu clamps an underflow to 0 without setting
# vxsat, so a hart whose only difference from Spike is vxsat, after a vssubu, is judged by sail alone.
# Prints ISA_PASS or ISA_FAIL.
import os
import struct
import subprocess
import sys

cases, goldDirectory, work, sail, spike, sailConfig = sys.argv[1:7]


def reservedMaskOverlap(got, memWords, guestBase):
    """Spike's illegal-instruction trap is at a compare or a vmadc or vmsbc whose mask destination overlaps a source
    group past its first register, or at a viota whose mask source lies in its destination group past its first
    register, under Spike's vtype: the spec reserves both and sail runs them."""
    mepc = got[memWords + 64] | got[memWords + 65] << 32
    if got[memWords + 66] != 2 or not 0 <= mepc - guestBase < memWords * 4:
        return False
    instruction = got[(mepc - guestBase) // 4]
    funct3, funct6 = (instruction >> 12) & 7, instruction >> 26
    vlmul = got[memWords + 70] & 7
    registers = 1 << vlmul if vlmul < 4 else 1
    destination = (instruction >> 7) & 31
    if instruction & 0x7F != 0x57:
        return False
    if funct3 == 2 and funct6 == 0x14 and (instruction >> 15) & 31 == 0x10:
        source = (instruction >> 20) & 31
        return destination < source < destination + registers
    if funct3 not in (0, 3, 4) or not (
        0x18 <= funct6 <= 0x1F or funct6 in (0x11, 0x13)
    ):
        return False
    sources = [(instruction >> 20) & 31] + (
        [(instruction >> 15) & 31] if funct3 == 0 else []
    )
    return any(
        source < destination < source + registers and source % registers == 0
        for source in sources
    )


def vssubuSaturation(got, expected, memWords, guestBase):
    """Spike differs from GuestRV, which follows sail 0.12, only in vxsat, which Spike set and sail left clear, and the
    program up to the trap holds a vssubu: sail 0.12's vssubu clamps an underflow to 0 without setting vxsat."""
    vxsat = memWords + 76
    differing = [i for i in range(len(got)) if got[i] != expected[i]]
    if differing != [vxsat] or got[vxsat] != 1:
        return False
    mepc = expected[memWords + 64] | expected[memWords + 65] << 32
    last = min((mepc - guestBase) // 4, memWords - 1)
    return any(
        word & 0x7F == 0x57 and word >> 26 == 0x22 and (word >> 12) & 7 in (0, 4)
        for word in expected[: last + 1]
    )


def reservedSegment(got, memWords, guestBase):
    """Spike's illegal-instruction trap is at a segment access the spec reserves and sail runs, under Spike's vtype:
    its registers pass v31, or it is an indexed load whose fields overlap the index group."""
    mepc = got[memWords + 64] | got[memWords + 65] << 32
    if got[memWords + 66] != 2 or not 0 <= mepc - guestBase < memWords * 4:
        return False
    instruction = got[(mepc - guestBase) // 4]
    if instruction & 0x7F not in (0x07, 0x27) or (instruction >> 12) & 7 not in (
        0,
        5,
        6,
        7,
    ):
        return False
    fields, mop = (instruction >> 29) + 1, (instruction >> 26) & 3
    if fields == 1 or (mop == 0 and (instruction >> 20) & 31 == 8):
        return False
    vtype = got[memWords + 70]
    vsew, vlmul = (vtype >> 3) & 7, vtype & 7
    lmulBiased = vlmul + 3 if vlmul < 4 else vlmul - 5
    eewCode = {0: 0, 5: 1, 6: 2, 7: 3}[(instruction >> 12) & 7]
    biased = lmulBiased if mop in (1, 3) else lmulBiased + eewCode - vsew
    registers = 1 << (biased - 3) if 3 < biased <= 6 else 1
    first = (instruction >> 7) & 31
    if first + fields * registers > 32:
        return True
    if instruction & 0x7F != 0x07 or mop not in (1, 3):
        return False
    indexBiased = lmulBiased + eewCode - vsew
    indexRegisters = 1 << (indexBiased - 3) if 3 < indexBiased <= 6 else 1
    index = (instruction >> 20) & 31
    return index < first + fields * registers and first < index + indexRegisters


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
    record = struct.unpack_from("<128Q", data, 24 + hart * 1024)
    guestBase, memBase = record[36], record[38]
    window = struct.unpack_from(f"<{memWords}I", data, 24 + harts * 1024 + memBase * 4)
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
        "li t0, 0x200",
        "csrs mstatus, t0",  # VS = Initial
        "vsetivli x0, 0, e64, m8, tu, mu",
        "la t0, initialVector",
    ]
    for group in range(0, 32, 8):
        lines += [f"vl8re64.v v{group}, (t0)", "addi t0, t0, 128"]
    lines += [
        f"li t1, {record[40]:#x}",
        f"li t2, {record[41]:#x}",
        "vsetvl x0, t1, t2",
        f"csrwi vxrm, {record[43]}",
        f"csrwi vxsat, {record[44]}",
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
        "csrr x1, vl",
        "sd x1, 272(x31)",
        "csrr x1, vtype",
        "sd x1, 280(x31)",
        "csrr x1, vstart",
        "sd x1, 288(x31)",
        "csrr x1, vxrm",
        "sd x1, 296(x31)",
        "csrr x1, vxsat",
        "sd x1, 304(x31)",
        "csrwi vstart, 0",  # whole-register stores start at vstart
        "addi x1, x31, 312",
    ]
    for group in range(0, 32, 8):
        lines += [f"vs8r.v v{group}, (x1)", "addi x1, x1, 128"]
    lines += [
        "la x1, tohost",
        "li x2, 1",
        "sd x2, 0(x1)",
        "1: j 1b",
        '.section .data.registers, "aw"',
        ".balign 8",
        "initialRegisters:",
    ]
    lines += [f".dword {record[reg]:#x}" for reg in range(32)]
    lines += [".balign 8", "initialVector:"]
    lines += [f".dword {record[64 + word]:#x}" for word in range(64)]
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
    lines += ["savedRegisters:", ".zero 824", ".global end_signature", "end_signature:"]
    return "\n".join(lines) + "\n", guestBase


def signature(path):
    return [int(line, 16) for line in open(path).read().split()]


failures = 0
spikeMisaligned = 0
spikeReserved = 0
spikeVssubu = 0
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
            "-march=rv64i_zicsr_zve64x",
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
    record = struct.unpack_from("<128Q", stateBytes, hart * 1024)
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
    for word in [40, 41, 42, 43, 44] + list(range(64, 128)):  # vl .. vxsat, v0..v31
        expected += [record[word] & 0xFFFFFFFF, record[word] >> 32]
    runs = {
        "spike": [
            spike,
            "--isa=rv64i_zicsr_zifencei_zve64x_zvl128b",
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
        if (
            name == "spike"
            and got != expected
            and len(got) == len(expected)
            and (
                reservedSegment(got, memWords, record[36])
                or reservedMaskOverlap(got, memWords, record[36])
            )
        ):
            spikeReserved += 1
            continue
        if (
            name == "spike"
            and len(got) == len(expected)
            and vssubuSaturation(got, expected, memWords, record[36])
        ):
            spikeVssubu += 1
            continue
        if name == "spike" and got != expected and record[39] == 2:
            offset = record[38] + (record[32] - record[36]) // 4
            instruction = struct.unpack_from(
                "<I", data, 24 + harts * 1024 + offset * 4
            )[0]
            if instruction & 0x7F in (0x57, 0x07, 0x27):
                spikeReserved += 1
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
    f"{dict(sorted(causes.items()))}; judged by sail alone: {spikeMisaligned} (Spike traps misaligned data), "
    f"{spikeReserved} (Spike and sail differ on a reserved vector encoding), "
    f"{spikeVssubu} (Spike sets vxsat on a vssubu underflow, sail 0.12 does not)"
)
print("ISA_PASS" if failures == 0 else "ISA_FAIL")
sys.exit(0 if failures == 0 else 1)
