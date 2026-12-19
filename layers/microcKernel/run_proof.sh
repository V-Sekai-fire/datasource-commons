#!/usr/bin/env bash
# The first proof of the MicroC kernel design (layers/vsekaiCommons/design/ACCELERATOR.md, Level 1): one MicroC
# source, evalKernel's gold in Lean, the Slang print on every Vulkan device named, and the work-item-loop C print
# natively and as an rv64imac ELF. Every path must match the gold bit for bit, and every planted defect must fail.
#
#   run_proof.sh <out-dir> <device>...      devices are Vulkan UUIDs (GPU-xxxxxxxx-...) or a name substring
#
# Tools come from the environment: SLANGC (shader-slang 2026.21), QEMU_RISCV64 (qemu-user 11.1.2), clang with the
# riscv64 target and lld, gcc and the Vulkan loader. Prints PROOF_PASS or PROOF_FAIL.
set -euo pipefail
out=${1:?out dir}; shift
devices=("$@")
here=$(cd "$(dirname "$0")" && pwd)
: "${SLANGC:?set SLANGC}" "${QEMU_RISCV64:?set QEMU_RISCV64}"
fail() { echo "PROOF_FAIL ($1)"; exit 1; }

mkdir -p "$out"
(cd "$here/lean" && lake build microc_kernel_emit >/dev/null)
# The emitter writes the prints and the gold, and exits non-zero if evalKernel accepts any planted control.
"$here/lean/.lake/build/bin/microc_kernel_emit" "$out" > "$out/emit.txt" || fail "evalKernel accepted a control"
cp "$here"/host/*.c "$here"/host/*.h "$out/"
cd "$out"
for kernel in vector_add tree_sum vector_add_mutated; do
	"$SLANGC" "$kernel.slang" -target spirv -entry main -stage compute -o "$kernel.spv"
	spirv-val --target-env vulkan1.3 "$kernel.spv" || fail "$kernel.spv is not valid SPIR-V"
done
gcc -O2 -o vk_run vk_run.c -lvulkan
gcc -O2 -Wno-parentheses-equality -o cpu_native cpu_main.c
clang --target=riscv64 -march=rv64imac -mabi=lp64 -O2 -ffreestanding -nostdlib -static -fuse-ld=lld \
	-DFREESTANDING -Wno-parentheses-equality -o cpu_rv64imac.elf cpu_main.c

./cpu_native > path-native.txt
"$QEMU_RISCV64" ./cpu_rv64imac.elf > path-rv64imac.txt
for device in "${devices[@]}"; do
	tag=${device//[^A-Za-z0-9]/_}
	{
		./vk_run vector_add.spv "$device" 4 1000 a:256:0 b:256:1 c:256:-1
		./vk_run tree_sum.spv "$device" 2 1000 input:512:2 output:2:-1
	} > "path-gpu-$tag.txt" 2>> round_trips.txt
done

for path in path-*.txt; do
	diff -q gold.txt "$path" > /dev/null || { diff gold.txt "$path"; fail "$path differs from evalKernel"; }
	echo "match $path"
done
# Reverse control on the bytes: the `^` printed as `|` must change vector_add's c on the first device.
./vk_run vector_add_mutated.spv "${devices[0]}" 4 0 a:256:0 b:256:1 c:256:-1 > mutated.txt
[ "$(awk '$2=="c"{print $3}' mutated.txt)" != "$(awk '$1=="vector_add" && $2=="c"{print $3}' gold.txt)" ] ||
	fail "the mutated print matched the gold, so the comparison cannot see a printer defect"
echo "refused the mutated print (vector_add c differs)"
grep '^refused' emit.txt
cat round_trips.txt
echo "PROOF_PASS"
