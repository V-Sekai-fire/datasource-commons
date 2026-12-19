#!/usr/bin/env python3
# Compares two GuestRV dumps (state.bin and mem.bin) hart by hart: guestrv_diff.py <cases.bin> <dirA> <dirB> [limit]
import struct
import sys

FIELDS = [
    "pc",
    "status",
    "count",
    "budget",
    "guestBase",
    "memBytes",
    "memBase",
    "cause",
]
FIELDS += ["vl", "vtype", "vstart", "vxrm", "vxsat"]
cases, left, right = sys.argv[1:4]
limit = int(sys.argv[4]) if len(sys.argv) > 4 else 10
magic, harts, memWords = struct.unpack_from("<3Q", open(cases, "rb").read())


def load(directory, statePrefix="", memPrefix=""):
    state = open(f"{directory}/{statePrefix}state.bin", "rb").read()
    mem = open(f"{directory}/{memPrefix}mem.bin", "rb").read()
    return state, mem


def names(directory):
    import os

    return (
        ("gold-", "gold-")
        if os.path.exists(f"{directory}/gold-state.bin")
        else ("", "")
    )


a = load(left, *names(left))
b = load(right, *names(right))
shown = 0
differing = 0
for hart in range(harts):
    sa = struct.unpack_from("<128Q", a[0], hart * 1024)
    sb = struct.unpack_from("<128Q", b[0], hart * 1024)
    ma = a[1][hart * memWords * 4 : (hart + 1) * memWords * 4]
    mb = b[1][hart * memWords * 4 : (hart + 1) * memWords * 4]
    if sa == sb and ma == mb:
        continue
    differing += 1
    if shown >= limit:
        continue
    shown += 1
    parts = []
    for index in list(range(45)) + list(range(64, 128)):
        if sa[index] != sb[index]:
            if index < 32:
                name = f"x{index}"
            elif index < 64:
                name = FIELDS[index - 32]
            else:
                name = f"v{(index - 64) // 2}.{(index - 64) % 2}"
            parts.append(f"{name} {sa[index]:#x} != {sb[index]:#x}")
    words = [
        i for i in range(memWords) if ma[4 * i : 4 * i + 4] != mb[4 * i : 4 * i + 4]
    ]
    if words:
        parts.append(
            f"{len(words)} memory words, first at byte offset {words[0] * 4:#x}"
        )
    print(f"hart {hart}: " + "; ".join(parts))
print(f"{differing} of {harts} harts differ")
