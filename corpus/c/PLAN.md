# C & C Preprocessor Grammar Plan (`corpus/c/`)

> **Goal:** Complete C standard coverage (`c79` through `c23`), full GCC/Clang/PCC-matching preprocessor (`cpp.hbnf`), and downstream compiler/LLVM integration.
> **Engine Dependencies:** See [`../../ROADMAP.md`](../../ROADMAP.md) Phases 0, 1, 3, and 4 (C99/C++ output gate Q21, `§26/21` NUL handling, `languages/` backend parity for typedef context & `cpp.hbnf`).

---

## Already Built (`main` `35603f4`)

- [x] **Six C grammars:** `c79` (checked on UNIX/32V), `c89`, `c99`, `pcc99`, `gnu99`, `c11` (measured against `gcc -fsyntax-only` and the SQLite amalgamation).
- [x] **C Preprocessor (`cpp.hbnf` + `cpp-gnu.hbnf`, C-only):** `#`, `##`, `__VA_ARGS__`, `__VA_OPT__`, `#if`/`#elif`, `#include`/`#include_next`/`#import`/`#embed`, `#pragma once`, `_Pragma`, `#line`, `__LINE__`/`__FILE__`/`__COUNTER__`/`__DATE__`/`__TIME__`, digraphs, trigraphs, phase 1–2 line splices, `hiding` blue-paint non-self-expansion, 400+ GCC 16.2 predefined macros and `__has_*` probes (`tests/cpp.sh`: 1,246 checks; 385/565 `gcc.dg/cpp` files identical to GCC 16.2).

---

## Preprocessor redesign (the author, 2026-12-23; details tbd)

- [ ] **Every C grammar includes the preprocessor.** `cpp` passes its AST directly down to the C parser: one program, no text handed between two passes, as the first C compiler had its preprocessor inside one binary.
- [ ] **The preprocessor and the parser play tag** (the author, 2026-12-23): control passes back and forth between them and they operate as one unified grammar. The preprocessor may be written as its own grammar and included in the C grammar, if that is easier.
- [x] **The merged grammar round trips** (the author, 2026-12-26): pretty-printing a source file gives back that file, laid out, with its `#include` and `#define` lines, its macro uses and the branches not taken as written; the expansion is for the parser to read, not for the printer.  Built for GNU C99 (2026-12-26): `pp-cpp.c` (README).
  - The design (the author, 2026-12-26): the `cpp` pass is there so that the file can be parsed properly and written back with its formatting, nothing expanded in the output.  The parser logs the declarations of types as it goes, for the output stage to use.
  - `cpp.hbnf` was meant as a proper preprocessor, to be merged into the C grammars (the author, 2026-12-26).  Done for parsing that day: `gnu99-cpp.hbnf` (README), on the engine's "rules run by white space".  Still to do: the same merge for the other C versions.
- [ ] **The merged parse is slow on headers** (measured 2026-12-27, ten system headers): 3.9 s, against 0.05 s for `gcc -fsyntax-only`; `cpp.hbnf` alone takes 0.27 s and `gnu99.hbnf` alone 0.85 s on gcc's output.  A guess, not measured: each backtrack of the C rules over `#define` lines obeys them again.
- [ ] **A matching preprocessor for each C version:** `c79`, `c89`, `c99`, `pcc99`, `gnu99`, `c11`, and `c17` and `c23` when written, each get their own `cpp`.
- [ ] **Cut `cpp.hbnf` down with the rewrite rules.** Interleaving native code and grammar rules is the intended use; the measure is total lines.
- [ ] **Tables do not count toward the line limit.** `cpp-gnu.hbnf` is mostly constants and defines a compiler brings with it (predefined macros, the `__has_*` answers).
- [ ] **Find the common core.** Compare GCC, LLVM/Clang, PCC and TinyCC (`tcc`) preprocessor output on various platforms.
- [ ] **Document the "hidden" stuff:** what each preprocessor brings to the table beyond the common core, per compiler and platform.

---

## Remaining Work (Ordered)

1. [ ] **Close remaining `cpp.hbnf` vs. GCC 16.2 diffs (180/565 `gcc.dg/cpp`):**
   - Blanks inside `#` stringification of an argument expanded from an empty arg.
   - `#elifdef` and `#elifndef` (C23).
   - Directives nested inside macro arguments.
   - `#pragma GCC poison`, `dependency`, `system_header`.
   - C23 `::` token and UCNs in identifiers (spelling & validity).
   - `#if` expression diagnostic wording; flags `-traditional-cpp`, `-C`, `-fpreprocessed`, `-ftrack-macro-expansion`, and `# line` markers.
   - Run differential checks against `pcc` where installed (`R695`) and strip local build paths from `cpp-gnu.hbnf:418`.
2. [ ] **C17 and C23 grammars:**
   - Add `c17.hbnf` and `c23.hbnf` (`nullptr`, `constexpr`, `typeof`/`typeof_unqual`, `[[attributes]]`, `bool`/`true`/`false` keywords, `auto` type inference, `#embed`, binary literals, digit separators, empty initializers `{}`).
   - Differential-test against `gcc -std=c17` / `-std=c23` and `clang`.
3. [ ] **Multi-backend parity:**
   - Verify C typedef contexts in Rust, Zig, and Ada (`ROADMAP.md` Phase 4).
   - Reduce native C in `cpp.hbnf` (currently ~1,190 of 1,409 lines) once rewrite/pipeline facilities mature (generated tables do not count toward the line limit; the author, 2026-12-23).
4. [ ] **Downstream compiler experiments (after front ends):**
   - Wire C grammar `%action`/`%emit` into LLVM ORC JIT and `liblld` (`RFCPLAN` step 16).
   - Exploratory: `c79` front end targeting C4.
