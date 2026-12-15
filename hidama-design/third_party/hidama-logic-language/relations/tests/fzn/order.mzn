% Order, difference and a sum: int_lt, int_ne, int_lin_eq.
array[1..3] of var 1..3: a;
constraint a[1] < a[2];
constraint a[2] != a[3];
constraint a[1] + a[3] = 4;
solve satisfy;
