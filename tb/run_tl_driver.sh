#!/usr/bin/env bash
# Phase 2 smoke test for the tl_test DV layer (driver + rand master/slave over the TileLink interface).
# Builds tb_tl_driver with Verilator, then runs:
#   * a positive phase: 200 legal random messages -> the bound tl_assert checker must stay silent;
#   * a negative phase (+NEGALIGN): one misaligned Get -> the checker must fire.
# Requires Verilator >= 5.x (--timing).
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
BUILD="$HERE/build_tl_driver"
mkdir -p "$BUILD"

echo "== Bender wiring (test + tb target file list) =="
if bender script flist -t test -t simulation -t tb > "$BUILD/sources.f" 2>/dev/null; then
  grep -E "rtl/tl_|test/tl_|tb/tb_tl_driver" "$BUILD/sources.f" | sed "s|$ROOT/||"
else
  echo "(bender flist unavailable — using explicit file list)"
fi

FILES="$ROOT/rtl/tl_pkg.sv $ROOT/test/tl_intf.sv $ROOT/test/tl_test.sv $ROOT/test/tl_assert.sv $HERE/tb_tl_driver.sv"

echo
echo "== build =="
if ! verilator --binary --timing --assert -Wno-fatal -j 0 \
      +incdir+"$ROOT/include" $FILES --top-module tb_tl_driver \
      --Mdir "$BUILD/obj" -o Vtb > "$BUILD/build.log" 2>&1; then
  echo "BUILD FAILED — see $BUILD/build.log"; tail -40 "$BUILD/build.log"; exit 1
fi

VIOL='Assertion failed|\[tl_assert\]'
run () { # <logfile> [plusarg]
  "$BUILD/obj/Vtb" ${2:-} > "$1" 2>&1
  grep -cE "$VIOL" "$1"
}

echo "== positive run (expect NO violations) =="
pos_hits=$(run "$BUILD/pos.log")
pos_done=$(grep -c "positive random phase done" "$BUILD/pos.log")
echo "== negative run: +NEGALIGN (expect a violation) =="
nalign_hits=$(run "$BUILD/neg_align.log" +NEGALIGN)

echo
echo "================ tl_driver smoke result ================"
echo "positive phase reached : $pos_done     (want 1)"
echo "positive violations    : $pos_hits     (want 0)"
echo "NEGALIGN violations    : $nalign_hits  (want >= 1)"
if [ "$pos_done" -ge 1 ] && [ "$pos_hits" -eq 0 ] && [ "$nalign_hits" -ge 1 ]; then
  echo "RESULT: PASS — silent on legal random traffic, fires on the injected violation"
  grep -hoE "\[tl_assert\][^\"]*" "$BUILD/neg_align.log" | sort -u | sed 's/^/    /'
else
  echo "RESULT: FAIL"
  for f in pos neg_align; do echo "-- $f.log tail --"; tail -20 "$BUILD/$f.log"; done
fi
echo "======================================================="
echo "logs: $BUILD/{build,pos,neg_align}.log"
