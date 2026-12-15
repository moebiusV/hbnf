# C++ Grammar Plan (`corpus/cpp/`)

> **Goal (`R594`, `R595`, `R598`–`R600`, `R673`):** Separate front-end grammar per C++ standard through a complete **C++23** front end (including preprocessor), reading like ISO Annex A and staying near the **5,000-line soft limit per grammar** (`R600`).
> **Status:** Not yet started (`corpus/cpp/` has no grammars yet).
> **Hard Engine Blockers (must land in [`../../ROADMAP.md`](../../ROADMAP.md) Phases 0, 1, 3 first):**
> - `§26/50` Unicode range-table blowup (UAX #31 `XID_Start`/`XID_Continue`)
> - `§26/21` embedded NUL truncation (`parse_text_n`)
> - `§26/48` factoring enabled with first-byte dispatch / leading blocks (`A<B<C<D>>>`)
> - **GLR** ("pay only for what is used", `R343`) + SPPF merging / selective memoization
> - **Indirect left recursion** (`R168`)
> - **Scoped symbol-table / namespace facts** (beyond flat LIFO `context`)
> - **Annex A surface sugar** (`opt`, `X-seq`, `X-list`, `R594`)
> - **Bounded islands** (for delayed class-body parsing if deferred rather than GLR-disambiguated)
> - **Rewrite hygiene** & **C++-clean generated C** (`g++` compile gate)

---

## Implementation Order

1. [ ] **Confirm version order with author (`ROADMAP.md` §6 Q6):**
   - Separate grammar per standard (`R599`: e.g. C++98/03, C++11, C++14, C++17, C++20, C++23), with C++23 as the completeness reference (`R598`).
2. [ ] **C++23 Preprocessor (`corpus/cpp/cpp23.hbnf`):**
   - Build from `corpus/c/cpp.hbnf` with C++ Phases 1–4 differences:
     - **Raw string literals `R"d(...)d"`** matched with `$D` *before* backslash-newline splicing and comment stripping.
     - **Digit separators** (`1'000'000`), **user-defined literals** (`123_km`), `\N{...}` and `\u{...}` escapes.
     - `#elifdef`, `#elifndef`, `#warning`, alternative tokens (`and`, `or`, `not`, `<%`, `%>`, `%:%:`).
     - C++20/23 module directives (`export module`, `import <header>;`, `module;`).
     - `g++ -std=c++23` and `clang++ -std=c++23` predefined/`__cpp_*` tables.
3. [ ] **Core Annex A Grammar & Scoped Lookup:**
   - Engine: named scopes (`%scope(N)`, `x in types within N`, `%import N`) are built in C (`tests/scopes.sh`, 2026-12-12) for namespaces, `A::B::f`, `using namespace` and base classes; GLR is re-scoped against what they leave.
   - Express grammar using Annex A surface forms (`opt`, `X-seq`, `X-list`, `one of`, parameterised angle-bracket context `expr(angle)`).
   - Distinguish **type vs. template vs. concept vs. namespace vs. value** across namespaces, `using namespace`, class inheritance, out-of-line `Outer<T>::Inner::f()`, and C++20/23 "down with `typename`".
   - Handle operator overloading (`operator()`, `operator[]`, `operator new[]`, `operator delete[]`, `operator""_x`, `operator T*`, `operator<` vs. template argument list — surface forms already smoke-tested in `tests/operators.sh`, `R673`).
4. [ ] **Ambiguity & Delayed Class-Body Parsing:**
   - Resolve Most Vexing Parse (`T(x);`, `T a(b);`), `type-id` vs. `expression` (`sizeof`, casts, template arguments `foo<A(B)>`), and `requires`-expressions via GLR + scoped lookup.
   - Handle **delayed class-body parsing** (member function bodies, default member initializers, default arguments, `noexcept(...)` referencing types/templates declared later in the same `class { ... }`) via bounded-island deferred re-parse or GLR + post-parse disambiguation.
5. [ ] **C++20 / C++23 Syntax Specifics:**
   - Right-angle-bracket splitting (`>>`, `>>=`, `>>>`) interacting with `>=`, `<=>`, and fold expressions.
   - `[[attributes]]` vs. lambdas (`[]<class T>(this auto&& self) static -> R requires C<T> {}`) vs. C++23 multidimensional subscripts (`a[b, c]`).
   - Contextual keywords (`final`, `override`, `import`, `module`), coroutines (`co_await`, `co_yield`, `co_return`), `if consteval`, `auto(x)`, `deducing this`, concepts & constraints.
6. [ ] **Verification & Scale Gate:**
   - Differential-test against `g++ -std=c++23 -fsyntax-only` and `clang++ -std=c++23 -fsyntax-only`.
   - Stress-test and profile on 1–3 MB preprocessed libstdc++/libc++ STL headers (`<ranges>`, `<algorithm>`, `<format>`) to verify GLR/memoization scales linearly.
   - Measure grammar + epilogue size against the 5,000-line soft limit alongside `bench/notation.sh` counts.
