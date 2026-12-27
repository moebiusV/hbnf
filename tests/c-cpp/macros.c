#define N 3
#define SQ(x) ((x) * (x))
#define INT int
#define DECL(t, n) t n##_v
#define STR(x) #x
#if N > 2
typedef INT num_t;
#else
typedef char num_t;
#endif
DECL(num_t, a)[N];
const char *s = STR(a + b);
int f(void)
{
#ifdef NOPE
    this is not C
#elif defined(N)
    return SQ(a_v[0] + N);
#endif
}
