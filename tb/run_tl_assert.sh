#!/usr/bin/env bash
# Phase 1 smoke test for the tl_assert protocol checker.
# Builds tb_tl_assert with Verilator, then runs one positive phase (legal traffic incl. bursts ->
# checker silent) and three negative phases (+NEGALIGN, +NEGBURST, +NEGSRCREUSE -> checker must fire).
# Requires Verilator >= 5.x (--timing).
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
BUILD="$HERE/build_tl_assert"
mkdir -p "$BUILD"

echo "== Bender wiring (test + simulation target file list) =="
if bender script flist -t test -t simulation > "$BUILD/sources.f" 2>/dev/null; then
  grep -E "rtl/tl_|test/tl_|tb/tb_" "$BUILD/sources.f" | sed "s|$ROOT/||"
else
  echo "(bender flist unavailable — using explicit file list)"
fi

FILES="$ROOT/rtl/tl_pkg.sv $ROOT/test/tl_assert.sv $HERE/tb_tl_assert.sv"

echo
echo "== build =="
if ! verilator --binary --timing --assert -Wno-fatal -j 0 \
      +incdir+"$ROOT/include" $FILES --top-module tb_tl_assert \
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
pos_done=$(grep -c "positive phase done" "$BUILD/pos.log")
echo "== negative run: +NEGALIGN (expect a violation) =="
nalign_hits=$(run "$BUILD/neg_align.log" +NEGALIGN)
echo "== negative run: +NEGBURST (expect a violation) =="
nburst_hits=$(run "$BUILD/neg_burst.log" +NEGBURST)
echo "== negative run: +NEGSRCREUSE (expect a violation) =="
nsrc_hits=$(run "$BUILD/neg_src_reuse.log" +NEGSRCREUSE)
echo "== negative run: +NEGRESPNOREQ (expect a violation) =="
nrnr_hits=$(run "$BUILD/neg_resp_no_req.log" +NEGRESPNOREQ)

echo
echo "================ tl_assert smoke result ================"
echo "positive phase reached : $pos_done     (want 1)"
echo "positive violations    : $pos_hits     (want 0)"
echo "NEGALIGN violations    : $nalign_hits  (want >= 1)"
echo "NEGBURST violations    : $nburst_hits  (want >= 1)"
echo "NEGSRCREUSE violations : $nsrc_hits  (want >= 1)"
echo "NEGRESPNOREQ violations: $nrnr_hits  (want >= 1)"
if [ "$pos_done" -ge 1 ] && [ "$pos_hits" -eq 0 ] && [ "$nalign_hits" -ge 1 ] && [ "$nburst_hits" -ge 1 ] && [ "$nsrc_hits" -ge 1 ] && [ "$nrnr_hits" -ge 1 ]; then
  echo "RESULT: PASS — silent on legal single-beat + burst traffic, fires on injected violations"
  grep -hoE "\[tl_assert\][^\"]*" "$BUILD/neg_align.log" "$BUILD/neg_burst.log" "$BUILD/neg_src_reuse.log" "$BUILD/neg_resp_no_req.log" | sort -u | sed 's/^/    /'
else
  echo "RESULT: FAIL"
  for f in pos neg_align neg_burst neg_src_reuse neg_resp_no_req; do echo "-- $f.log tail --"; tail -15 "$BUILD/$f.log"; done
fi
echo "======================================================="
echo "logs: $BUILD/{build,pos,neg_align,neg_burst,neg_src_reuse}.log"
