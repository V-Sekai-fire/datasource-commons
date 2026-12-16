# SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
# SPDX-License-Identifier: MIT
#
# profsum.py - classify bpftrace on-CPU samples (evidence/ip_<eng>.txt + maps_<eng>.txt) by
# module (JIT emitted code / bench binary / libc / libstdc++) and symbolize the hot
# bench-binary frames with addr2line. Run: python3 -I profsum.py .
import subprocess, sys, collections, os, re

D = sys.argv[1]
BIN = os.path.join(D, "build", "bench")

def load_maps(eng):
    regs = []  # (start,end,offset,path)
    for ln in open(os.path.join(D, "evidence", "maps_%s.txt" % eng)):
        m = re.match(r'([0-9a-f]+)-([0-9a-f]+) (\S+) ([0-9a-f]+) \S+ \d+ *(.*)', ln)
        if not m: continue
        s, e, perm, off, path = m.groups()
        if 'x' not in perm: continue
        regs.append((int(s, 16), int(e, 16), int(off, 16), path.strip()))
    return regs

def region_of(regs, ip):
    for s, e, off, path in regs:
        if s <= ip < e:
            name = path if path else "[JIT emitted code]"
            return name, s, off
    return "[unknown]", 0, 0

def a2l_batch(binpath, loadbias, vaddrs):
    if not vaddrs: return {}
    # ELF vaddr = runtime_ip - loadbias
    args = ["addr2line", "-f", "-C", "-e", binpath] + ["0x%x" % (v - loadbias) for v in vaddrs]
    out = subprocess.run(args, capture_output=True, text=True).stdout.splitlines()
    res = {}
    for i, v in enumerate(vaddrs):
        fn = out[2*i] if 2*i < len(out) else "??"
        res[v] = fn
    return res

for eng in ("interp", "aot", "jit"):
    regs = load_maps(eng)
    # load bias of the bench binary (treat p_vaddr == file offset for the r-x segment)
    binreg = [r for r in regs if r[3].endswith("/bench")]
    binbias = (binreg[0][0] - binreg[0][2]) if binreg else 0
    bymod = collections.Counter()
    binaddrs = collections.Counter()
    total = 0
    for ln in open(os.path.join(D, "evidence", "ip_%s.txt" % eng)):
        ip, cnt = ln.strip().split(":")
        ip = int(ip); cnt = int(cnt); total += cnt
        name, s, off = region_of(regs, ip)
        short = name.split("/")[-1] if name.startswith("/") else name
        if "[JIT emitted code]" == name: short = "[JIT emitted code]"
        bymod[short] += cnt
        if name.endswith("/bench"):
            binaddrs[ip] += cnt
    print("=== %s : %d on-CPU samples ===" % (eng, total))
    for mod, c in bymod.most_common():
        print("  %5.1f%%  %s" % (100.0*c/total, mod))
    # symbolize the top bench-binary frames
    tops = [ip for ip, _ in binaddrs.most_common(18)]
    names = a2l_batch(BIN, binbias, tops)
    agg = collections.Counter()
    for ip, c in binaddrs.items():
        if ip in names:
            agg[names[ip]] += c
    seen = collections.Counter()
    for ip in tops:
        seen[names[ip]] += binaddrs[ip]
    print("  -- top symbolized bench-binary functions --")
    for fn, c in seen.most_common(10):
        print("     %5.1f%%  %s" % (100.0*c/total, fn))
    print()
