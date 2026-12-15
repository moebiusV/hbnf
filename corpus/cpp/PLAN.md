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
   - **Measured 2026-12-12 (`corpus/cpp/slice/ambig.hbnf`, `tests/cpp-ambig.sh`; C, named scopes + `--forks`):** the slice holds the ambiguous C++ statements (`T(x);` declaration or call, `T a(b);` variable with an initializer or function declaration, `a*b;` pointer declaration or product, `a<b>c;` template-id declaration or comparisons, `a<b>(c);` function-template call or comparisons, `A::f(x);`, `A<A<B>> c;` with the `>>` glued) over namespaces, classes with bases, `using namespace` and templates, with `types`, `templates`, `funcs` and `values` as separate contexts.  **27 of 28 statements read as the standard demands**, in the plain parser and with `--forks` alike: a name settles every ambiguity (a lookup in the scope the name is found from), the alternatives written most specific first.  Names declared nowhere are refused, as the standard does.
   - **Speed (CPU 5, `-O2`):** nested template-ids 200 deep, valid and with one `>` short, 4 ms; 10,000 declarations 5 ms; 1,000 namespaces with 1,000 qualified calls 7 ms; 1,000 ambiguous statements 5 ms.  No blowup: nothing in the slice asks for memoization.
   - **Gap 1, the delayed class body:** `class C { void f() { return m; } int m; };` is valid C++ (a member function body sees the whole class) and the parser refuses it, since `m` is not yet declared where the body is read.  This is the bounded island (`guest.rule in $R`, built in C: read the body again after the class), not GLR.  Listed in `tests/cpp-ambig/known-gaps.txt`.
   - **Gap 2, `--forks` did not retry where a block follows (the engine) — CLOSED 2026-12-12 (`Fork_Safe_Block`, `tests/forks.sh` `blocks.hbnf`; the text below is what was found):** a type name that is also a scope (`class A { class T { }; }; A::T x;`: `A` is a type, so `qtype` takes `A` and the sequence fails at `::`) is saved by `--forks` in a plain grammar, but not in a sequence that has a `%bind`, an `as`, an `in` test or a `%scope` after the rule it would retry: the emitter forks only where `for all X in K + 1 .. Last => Els (X).Kind /= Block` (`hbnf_c.adb`, around the `Forked` constant).  Every C++ declaration binds its declarator, so `--forks` is of no use there; ordering the alternatives longest first (as the slice does) solves this case, but not one that only the rest of the statement can decide.  `tests/cpp-ambig/forks-block.hbnf` shows it, with the same grammar made to work by ordering and by leaving the `%bind` out.
   - **What it says about GLR:** C++ was designed to be parsed with a symbol table; the ambiguities that remain after lookup are settled by rules of the standard (a name is a non-type unless `typename`), not by keeping both parses.  So nothing here needs a forest or memoization.  What the slice needs is gap 1 (an island, built); gap 2 (a fork resuming through context blocks, undone by the mark) was built the same day, at the author's word, and also showed a scope made by an abandoned guess had to be undone (it is now logged).  GLR stays open, to be re-scoped when a grammar shows an input that lookup and ordering cannot settle (the ALGOL 68 plan names mode-cast versus call/slice).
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
