#include "shapes.h"
#include "shapes.h"
#define AREA(s) ((s)->side[0] * (s)->side[1])
int area(shape_t *p) { return AREA(p) + SIDES; }
