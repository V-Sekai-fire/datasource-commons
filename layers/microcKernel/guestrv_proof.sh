#!/usr/bin/env bash
# The proof of GuestRV, the rv64i interpreter written in Trust-Lean MicroC (lean/GuestRV.lean), judged by the RISC-V
# specification. Four kinds of test:
#   gold       evalMicroC_uint64 over every hart, against the C print (native, and as an rv64imac ELF under qemu) and
#              the Slang print on every Vulkan device named: the same bytes for every register, pc, cause and word.
#   judge      `spec` cases on sail-riscv 0.12 (the Sail model of the spec) and Spike: registers, mepc, mcause and
#              memory at each hart's trap.
#   invariant  in the gold: x0 zero, count within budget, status and cause consistent; the step-wise harness equals
#              one evaluation of the whole loop.
#   fuzz       seeded random programs, `spec` (every trap kind) and `loops` (long legal runs, also against FlowRV,
#              the interpreter GuestRV replaces).
# Controls that must fail in the same run: a planted printer defect (arithmetic right shift printed as logical) on
# the first device must differ from the gold and must be refused by the judge; cases where nothing runs must be
# refused. Then the speed of GuestRV on each GPU against the vector_add kernel's SPIR-V doing the same work.
#
#   guestrv_proof.sh <out-dir> <device>...      devices are Vulkan UUIDs (GPU-xxxxxxxx-...) or a name substring
#
# Tools from the environment: SLANGC (shader-slang 2026.21), QEMU_RISCV64 (qemu-user 11.1.2), SAIL (sail-riscv 0.12
# sail_riscv_sim), SPIKE (spike), DTC (dtc's bin directory, which Spike needs), clang with the riscv64 target and
# lld, gcc, g++ and the Vulkan loader. Prints GUESTRV_PROOF_PASS or GUESTRV_PROOF_FAIL.
set -euo pipefail
out=$(mkdir -p "${1:?out dir}" && cd "$1" && pwd); shift
devices=("$@")
here=$(cd "$(dirname "$0")" && pwd)
repository=$(cd "$here/../.." && pwd)
: "${SLANGC:?}" "${QEMU_RISCV64:?}" "${SAIL:?}" "${SPIKE:?}" "${DTC:?}"
export PATH="$DTC:$PATH"
fail() { echo "GUESTRV_PROOF_FAIL ($1)"; exit 1; }

(cd "$here/lean" && lake build guestrv_emit microc_kernel_emit > /dev/null)
emit="$here/lean/.lake/build/bin/guestrv_emit"
cp "$here"/host/* "$out/"
cd "$out"
gcc -O2 -o guestrv_cases guestrv_cases.c
gcc -O2 -o vk_run vk_run.c -lvulkan
g++ -std=c++20 -O2 -I"$repository" -o guestrv_flowrv guestrv_flowrv.cpp
mkdir -p prints
./guestrv_cases prints/cases.bin 1 2 10 loops
"$emit" prints prints/cases.bin > /dev/null
cp prints/guestrv_gen.c .
gcc -O2 -Wno-parentheses-equality -o guestrv_cpu guestrv_cpu.c
for shader in guestrv guestrv_broken; do
	"$SLANGC" "prints/$shader.slang" -target spirv -entry main -stage compute -o "$shader.spv"
	spirv-val --target-env vulkan1.3 "$shader.spv" || fail "$shader.spv is not valid SPIR-V"
done

# vk <spv> <device> <set> [dump-dir]: one dispatch over a case set.
vk() {
	local harts
	harts=$(od -An -t u8 -j 8 -N 8 "$3/cases.bin" | tr -d ' ')
	env VK_RUN_PUSH="$harts" ${4:+VK_RUN_DUMP="$4"} ./vk_run "$1" "$2" $(((harts + 63) / 64)) "${5:-0}" \
		"state:$((harts * 256)):@$3/cases.bin+24" "mem:$((harts * 4096)):@$3/cases.bin+$((24 + harts * 1024))"
}

check_set() {
	local set=$1
	"$emit" "$set" "$set/cases.bin" > "$set/emit.txt" || { cat "$set/emit.txt"; fail "the gold refused $set"; }
	./guestrv_cpu "$set/cases.bin" > "$set/path-native.txt"
	clang --target=riscv64 -march=rv64imac -mabi=lp64 -O2 -ffreestanding -nostdlib -static -fuse-ld=lld \
		-DFREESTANDING -DCASES_PATH="$out/$set/cases.bin" -Wno-parentheses-equality -o "$set/guestrv.elf" guestrv_cpu.c
	"$QEMU_RISCV64" "$set/guestrv.elf" > "$set/path-rv64imac.txt"
	for device in "${devices[@]}"; do
		vk guestrv.spv "$device" "$set" > "$set/path-gpu-${device//[^A-Za-z0-9]/_}.txt"
	done
	for path in "$set"/path-*.txt; do
		diff -q "$set/gold.txt" "$path" > /dev/null || fail "$path differs from the gold"
	done
	echo "$set: $(tail -1 "$set/emit.txt"); every path matches the gold"
}

for seed in 1 2 3 4; do
	mkdir -p "spec-$seed" && ./guestrv_cases "spec-$seed/cases.bin" "$seed" 128 1000
	check_set "spec-$seed"
	python3 guestrv_isa_check.py "spec-$seed/cases.bin" "spec-$seed" "spec-$seed/isa" "$SAIL" "$SPIKE" \
		sail-rv64iv.json > "spec-$seed/judge.txt" || { cat "spec-$seed/judge.txt"; fail "the spec judge refused spec-$seed"; }
	echo "spec-$seed: $(grep differences "spec-$seed/judge.txt")"
done
for seed in 1 2; do
	mkdir -p "loops-$seed" && ./guestrv_cases "loops-$seed/cases.bin" "$seed" 128 3000 loops
	check_set "loops-$seed"
	./guestrv_flowrv "loops-$seed/cases.bin" > "loops-$seed/flowrv.txt"
	diff -q "loops-$seed/gold.txt" "loops-$seed/flowrv.txt" > /dev/null || fail "FlowRV differs from GuestRV on loops-$seed"
	echo "loops-$seed: FlowRV matches"
done

# Controls.
vk guestrv_broken.spv "${devices[0]}" loops-1 > control-broken.txt
[ "$(grep state control-broken.txt)" != "$(grep state loops-1/gold.txt)" ] ||
	fail "the broken print matched the gold, so the comparison cannot see a printer defect"
echo "control: the broken print differs from the gold on loops-1"
mkdir -p control-judge
vk guestrv_broken.spv "${devices[0]}" spec-1 control-judge > /dev/null
if python3 guestrv_isa_check.py spec-1/cases.bin control-judge control-judge/isa "$SAIL" "$SPIKE" sail-rv64iv.json quiet \
	> control-judge/judge.txt; then
	fail "the judge accepted the broken print"
fi
echo "control: the judge refused the broken print ($(grep differences control-judge/judge.txt | cut -d';' -f1))"
mkdir -p control-blind && head -c 2048 /dev/zero > control-blind/zero.bin
./guestrv_cases control-blind/cases.bin 1 16 100 program=control-blind/zero.bin
if "$emit" control-blind control-blind/cases.bin > control-blind/emit.txt 2>&1; then
	fail "the gold accepted cases where nothing runs"
fi
echo "control: refused cases where nothing runs ($(grep FAIL control-blind/emit.txt))"

# Speed: 4096 harts of guestrv_bench.S (13 instructions per element, 256 elements each) against vector_add's SPIR-V
# over the same 4096 x 256 elements.
clang --target=riscv64 -march=rv64i -mabi=lp64 -nostdlib -static -fuse-ld=lld -Wl,-Ttext=0x80010000 -o bench.elf \
	guestrv_bench.S
llvm-objcopy -O binary -j .text bench.elf bench.bin
mkdir -p bench && ./guestrv_cases bench/cases.bin 11 4096 100000 program=bench.bin
./guestrv_cpu bench/cases.bin bench > bench/path-native.txt
./guestrv_flowrv bench/cases.bin > bench/flowrv.txt
diff -q bench/path-native.txt bench/flowrv.txt > /dev/null || fail "the speed program differs between GuestRV and FlowRV"
"$here/lean/.lake/build/bin/microc_kernel_emit" kernels > /dev/null
"$SLANGC" kernels/vector_add.slang -target spirv -entry main -stage compute -o vector_add.spv
for device in "${devices[@]}"; do
	vk guestrv.spv "$device" bench "" 30 > bench/gpu.txt 2>> speed.txt
	diff -q bench/path-native.txt bench/gpu.txt > /dev/null || fail "the speed program differs on $device"
	./vk_run vector_add.spv "$device" $((4096 * 4)) 200 a:$((4096 * 256)):0 b:$((4096 * 256)):1 \
		c:$((4096 * 256)):-1 2>> speed.txt > /dev/null
done
instructions=$(python3 -c "
import struct
data = open('bench/state.bin', 'rb').read()
print(sum(struct.unpack_from('<Q', data, hart * 1024 + 34 * 8)[0] for hart in range(len(data) // 1024)))")
echo "speed program: $instructions guest instructions over 4096 harts, 1048576 elements"
cat speed.txt
echo "GUESTRV_PROOF_PASS"
