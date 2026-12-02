#!/usr/bin/env bash
# Every test x N seeds, each run twice: clean synchronizers and with
# metastability injection. Usage: regress.sh <sim> <outdir> <seeds>
set -uo pipefail
SIM="$1"; OUT="$2"; SEEDS="${3:-4}"
JOBS="${JOBS:-$(nproc)}"
TESTS="cdc_random_test cdc_fast_to_slow_test cdc_slow_to_fast_test cdc_near_equal_test
       cdc_overflow_test cdc_reset_test"
mkdir -p "$OUT"; rm -f "$OUT"/*.log "$OUT"/*.dat

run_one() {
  local t=$1 s=$2 m=$3 tag="${1}_${2}_m${3}"
  "$SIM" +UVM_TESTNAME="$t" +verilator+seed+"$s" +cdc_meta="$m" \
         +verilator+coverage+file+"$OUT/$tag.dat" > "$OUT/$tag.log" 2>&1
  local clk; clk=$(grep -o 'clk_a [0-9.]* ns ([0-9]* MHz), clk_b [0-9.]* ns ([0-9]* MHz)' "$OUT/$tag.log" | head -1)
  if grep -q "TEST PASSED" "$OUT/$tag.log"; then echo "PASS $tag  [$clk]"; else echo "FAIL $tag  [$clk]"; fi
}
export -f run_one; export SIM OUT

for t in $TESTS; do for s in $(seq 1 "$SEEDS"); do for m in 0 50; do echo "$t $((s * 131 + 7)) $m"; done; done; done \
  | xargs -P "$JOBS" -n 3 bash -c 'run_one "$0" "$1" "$2"' | sort | tee "$OUT/results.txt"
pass=$(grep -c '^PASS' "$OUT/results.txt"); fail=$(grep -c '^FAIL' "$OUT/results.txt")
words=$(grep -h "delivered [0-9]* FIFO words" "$OUT"/*.log | sed 's/.*delivered \([0-9]*\) FIFO.*/\1/' | paste -sd+ | bc)
echo "-----------------------------------------------------------"
echo "regression: $pass passed, $fail failed; ${words:-0} FIFO words checked across random clock ratios"
command -v verilator_coverage >/dev/null && verilator_coverage --write "$OUT/merged.dat" "$OUT"/*.dat >/dev/null 2>&1
[ "$fail" -eq 0 ]
