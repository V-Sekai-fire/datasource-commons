% Two linear equations: int_lin_eq.
var 0..9: x;
var 0..9: y;
constraint x + y = 10;
constraint x - y = 4;
solve satisfy;
