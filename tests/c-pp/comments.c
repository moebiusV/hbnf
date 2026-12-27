/* head comment
 * second line */
#include <stddef.h>
#define TWICE(x) \
    ((x) * 2)

typedef struct node {   /* a node */
  struct node *next;    // the next one
  int v;
} node_t;


// sum of a list
static int sum(node_t *n /* may be null */, int a)
{ /* body */
    int s = 0;

    for (; n; n = n->next) /* each */ s += n->v;
#if 0
    s++;
#endif
    switch (a) {
    /* one */
    case 1: return s; // done
    default: break;
    }
    if (s) { s--; } /* after */ else s = f(/* none */);
    return s
    /* before semi */;
    // last in block
}

/* trailing */
