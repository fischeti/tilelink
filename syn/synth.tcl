# Copyright 2026 Tim Fischer
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

# Maps the top `TOP` onto ASAP7 for delay. Inputs from the environment: `TOP`, `FLIST` (a filelist),
# `PARAMS` (`name=value` pairs), `LIBS` (liberty files), `PERIOD` (ps, for buffering and sizing),
# `OUT` (output directory).
yosys -import
plugin -i slang

set top    $::env(TOP)
set out    $::env(OUT)
set libs   $::env(LIBS)
set params {}
foreach p $::env(PARAMS) { lappend params -G $p }
set dont_use {-dont_use *x1p*_ASAP7* -dont_use *xp*_ASAP7* -dont_use SDF* -dont_use ICG*}

read_slang -f $::env(FLIST) --top $top {*}$params
hierarchy -top $top
# ABC's `dc2`, in the default script of `synth`, turns the parallel-prefix adders of `techmap` back
# into ripple-carry ones.
synth -top $top -flatten -noabc

# Names each flop after its output, so that timing reports name the RTL signal.
yosys rename -wire -suffix _reg t:*DFF*

set liberty_args {}
foreach l $libs { lappend liberty_args -liberty $l }
dfflibmap {*}$liberty_args {*}$dont_use
# The default script without `dc2`, with buffering and sizing. Without a driving cell, ABC takes
# its inputs, flop outputs among them, as ideal and leaves their fanout unbuffered. The load is a
# few flop inputs, in fF.
set d $::env(PERIOD)
set f [open $out/abc.constr w]
puts $f "set_driving_cell BUFx2_ASAP7_75t_R"
puts $f "set_load 3.9"
close $f
set f [open $out/abc.script w]
puts $f "read_constr -v $out/abc.constr"
puts $f "strash; &get -n; &fraig -x; &put; scorr; strash; &get -n; &dch -f; &nf -D $d; &put"
puts $f "buffer -p; upsize -D $d; dnsize -D $d"
close $f
abc {*}$liberty_args {*}$dont_use -D $d -constr $out/abc.constr -script $out/abc.script
opt_clean

hilomap -singleton -hicell TIEHIx1_ASAP7_75t_R H -locell TIELOx1_ASAP7_75t_R L
setundef -zero
opt_clean -purge
tee -q -o $out/stat.json stat -json {*}$liberty_args
write_verilog -noattr -noexpr -nohex -nodec $out/netlist.v
