% Products, absolute value, maximum and remainder: int_times, int_abs, int_max, int_mod.
var -4..4: p;
var 0..16: q;
var 0..4: r;
constraint q = p * p;
constraint r = abs(p);
constraint max(p, 1) = 3;
constraint q mod 3 = 0;
solve satisfy;
