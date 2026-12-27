typedef struct node { struct node *next; int v[4]; } node_t;
enum e { A, B = 2 };
static const int t[] = { 1, 2, -3 };
int f(int a, char **s);
int f(int a, char **s){int i,n=0; node_t x = { 0 }; for(i=0;i<a;i++){ if(!s[i]) continue; else if (i>2) { n+=*s[i]; } else n--; } for(;;) break; do { ++n; } while (n < 10); while(n) n>>=1;
switch(n){case 1: return (int)sizeof(node_t); default: break;} x.v[0]=-a; x.next->v[1]=a?n:~a; goto out; out: return f(n, &s[0])&&x.v[0]; }
void g(void){}
