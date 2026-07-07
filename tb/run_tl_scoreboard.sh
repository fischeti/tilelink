#!/usr/bin/env bash
# Phase 3 smoke + regression for the tl_test scoreboard / monitor / golden-memory stack.
# A tl_rand_master drives legal random memory ops (Get/Put/PutPartial, single-beat + bursts) at the
# struct-ported tl_sim_mem golden slave; a passive tl_monitor feeds a tl_scoreboard that keeps its own
# byte-accurate golden memory and checks every response. A bound tl_assert must stay silent throughout.
#   * positive: a $urandom seed sweep -> every seed must PASS with the checker silent.
#   * negative: +INJECT -> tl_sim_mem corrupts one read response -> the scoreboard must fire.
# Requires Verilator >= 5.x (--timing).
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
BUILD="$HERE/build_tl_scoreboard"
mkdir -p "$BUILD"

echo "== Bender wiring (test + tb target file list) =="
if bender script flist -t test -t simulation -t tb > "$BUILD/sources.f" 2>/dev/null; then
  grep -E "rtl/tl_|test/tl_|tb/tb_tl_scoreboard" "$BUILD/sources.f" | sed "s|$ROOT/||"
else
  echo "(bender flist unavailable — using explicit file list)"
fi

FILES="$ROOT/rtl/tl_pkg.sv $ROOT/test/tl_intf.sv $ROOT/test/tl_test.sv $ROOT/test/tl_assert.sv \
$ROOT/test/tl_sim_mem.sv $HERE/tb_tl_scoreboard.sv"

# common_cells provides the FF register macros (common_cells/registers.svh) used by tl_sim_mem.
CC_INC="$(bender path common_cells 2>/dev/null)/include"

echo
echo "== build =="
if ! verilator --binary --timing --assert -Wno-fatal -j 0 \
      +incdir+"$ROOT/include" +incdir+"$CC_INC" $FILES --top-module tb_tl_scoreboard \
      --Mdir "$BUILD/obj" -o Vtb > "$BUILD/build.log" 2>&1; then
  echo "BUILD FAILED — see $BUILD/build.log"; tail -40 "$BUILD/build.log"; exit 1
fi

# The checker tags every violation `[tl_assert]`; the scoreboard tags every mismatch `[tl_scoreboard]`
# (its benign summary uses a `SCOREBOARD:` prefix instead, so it is not counted here).
VIOL='\[tl_assert\]|\[tl_scoreboard\]'
SEEDS="1 2 3 4 5 6 7 8"
all_pass=1

echo
echo "== positive seed sweep (expect PASS, checker + scoreboard silent) =="
for s in $SEEDS; do
  log="$BUILD/seed_$s.log"
  "$BUILD/obj/Vtb" +verilator+seed+"$s" +SEED="$s" > "$log" 2>&1
  viol=$(grep -cE "$VIOL" "$log")
  pass=$(grep -c "SCOREBOARD RESULT: PASS" "$log")
  info=$(grep -oE "checked [0-9]+ messages \([0-9]+ D beats\)" "$log" | head -1)
  if [ "$viol" -eq 0 ] && [ "$pass" -ge 1 ]; then
    printf "  seed %-2s : PASS (%s)\n" "$s" "$info"
  else
    printf "  seed %-2s : FAIL (violations=%s pass=%s)\n" "$s" "$viol" "$pass"
    all_pass=0
    tail -20 "$log"
  fi
done

echo
echo "== negative run: +INJECT (expect the scoreboard to fire) =="
inj_log="$BUILD/inject.log"
"$BUILD/obj/Vtb" +verilator+seed+1 +SEED=1 +INJECT > "$inj_log" 2>&1
inj_sb=$(grep -c "\[tl_scoreboard\]" "$inj_log")
inj_fail=$(grep -c "SCOREBOARD RESULT: FAIL" "$inj_log")
inj_asrt=$(grep -cE "\[tl_assert\]" "$inj_log")
printf "  scoreboard errors : %s (want >= 1)\n" "$inj_sb"
printf "  scoreboard verdict: %s FAIL line (want 1)\n" "$inj_fail"
printf "  checker violations: %s (want 0 — data errors are not protocol errors)\n" "$inj_asrt"

echo
echo "================ tl_scoreboard result ================"
if [ "$all_pass" -eq 1 ] && [ "$inj_sb" -ge 1 ] && [ "$inj_fail" -ge 1 ] && [ "$inj_asrt" -eq 0 ]; then
  echo "RESULT: PASS — clean across the seed sweep, scoreboard catches the injected corruption"
  rc=0
else
  echo "RESULT: FAIL"
  [ "$all_pass" -eq 1 ] || echo "  (a positive seed failed)"
  [ "$inj_sb"   -ge 1 ] || echo "  (+INJECT did not trip the scoreboard)"
  [ "$inj_fail" -ge 1 ] || echo "  (+INJECT did not produce a FAIL verdict)"
  [ "$inj_asrt" -eq 0 ] || echo "  (+INJECT unexpectedly tripped the protocol checker)"
  rc=1
fi
echo "======================================================"
echo "logs: $BUILD/{build,seed_*,inject}.log"
exit $rc
