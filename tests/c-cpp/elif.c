#define V 2
#if V == 1
this is not C
#elif V == 2
int two=__LINE__;
#elif V == 3
nor this
#else
nor this either
#endif
#ifdef NOPE
not this
#elif !defined V
not this
#elif V > 1 && \
      V < 3
#  if V == 9
not this
#  elif defined(V)
int f(int a){if(a)return V;return 0;}
#  else
not this
#  endif
#else
not this
#endif
#ifdef V
int kept=V;
#elif 1
not this
#endif
#ifndef V
not this
#elif V
  #if 0
  #elif 0
  #else
int last=V;
  #endif
#endif
