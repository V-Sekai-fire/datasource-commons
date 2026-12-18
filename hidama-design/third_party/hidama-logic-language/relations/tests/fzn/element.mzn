% An array element and a reified comparison: array_int_element, int_le_reif, bool_clause.
array[1..4] of int: c = [3, 1, 4, 1];
var 1..4: i;
var bool: b;
constraint c[i] = 4;
constraint b <-> (i > 2);
constraint b \/ (i = 1);
solve satisfy;
