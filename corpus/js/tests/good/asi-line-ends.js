// line ends that are not a line feed: U+2028, U+2029, and a comment that runs over a line
a b c
x = 1 y = 2
a/*
*/b
a /**/ /* */ b
a/*
*/++b
function* g() { yield/*
*/x }
function f() { return x }
