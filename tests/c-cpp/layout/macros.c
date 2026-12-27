#include <stddef.h>
#define BEGIN {
#define END }
#define EMPTY
#define LOG(...) (void)0
struct p { int x, y; };
static EMPTY int g(int *a,int n)
BEGIN
  struct p q=(struct p){1,2}; int i;
  for(i=0;i<n;i++) if(a[i]>0) q.x++; else q.y--;
  switch(q.x){case 1: return g(a,n-1); default: break;}
again: LOG("x", 1); if (i) goto again;
  return (q.x)+sizeof(int)+(*a);
END
