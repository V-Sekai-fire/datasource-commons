# Turns the Lean-emitted Turbo search (turbo_emit solve, int32) and its turbo_solve.exs driver into an int64 build:
# every int becomes int64_t, the +-infinity sentinels become +-(2^63 - 1). Spike only; the Lean source is unchanged.
import re, sys
slang, driver, out_dir = sys.argv[1:4]
s = open(slang).read().replace("int(2147483647u)", "int64_t(9223372036854775807ll)")
s = re.sub(r'\bint\b', 'int64_t', re.sub(r'\bint4\b', 'int64_t4', s))
open(f"{out_dir}/solve.slang", "w").write(s)
d = open(driver).read().replace("std::vector<int>", "std::vector<long long>").replace("int h[10]", "long long h[10]")
d = d.replace('"%d", &h[i]', '"%lld", &h[i]').replace('"%d %d", &root_lower[i], &root_upper[i]', '"%lld %lld", &root_lower[i], &root_upper[i]')
d = d.replace('fscanf(in, "%d", &x)', 'fscanf(in, "%lld", &x)').replace("control[11] = INT_MAX", "control[11] = LLONG_MAX")
d = d.replace("int* s = &state", "long long* s = &state").replace('"%d %d\\n", best_lower', '"%lld %lld\\n", best_lower')
d = d.replace('"error %d approx %d next %d\\n"', '"error %lld approx %lld next %lld\\n"')
d = d.replace('"block %d solutions %d bound %d nodes %d fails %d depth_max %d exhaustive %d\\n"', '"block %d solutions %lld bound %lld nodes %lld fails %lld depth_max %lld exhaustive %lld\\n"')
open(f"{out_dir}/driver.cpp", "w").write(d)
