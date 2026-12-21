/* clang differs */ /* an empty last argument of `...` leaves no blank after its comma in `#__VA_ARGS__`; one that only expands to nothing keeps it (clang does not) */
#define S(...) #__VA_ARGS__
#define X(...) S(__VA_ARGS__)
#define T(...) X(__VA_ARGS__,z)
#define U(...) S(__VA_ARGS__,z)
#define N(a,...) S(__VA_ARGS__,z)
const char *a[] = {
S(a, ), S( a , b , ), X(y, ), T(y, ), U(y, ), N(1, y, ),
U(y,   /* c */ ), U(y, E),
#define E
U(y, E), U( , ), U(, y), X( ) };
