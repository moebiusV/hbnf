# HyperBNF — Unified Design, Feature Checklist, and Implementation Roadmap

> **Baseline:** `main` (`35603f4`) · **Authority:** This document consolidates and replaces the eleven former planning, status, architecture, and decision files (`RFCPLAN.md`, `CONTEXTS.md`, `TODO.md`, `LANGUAGES.md`, `ARCHITECTURE-AUDIT.md`, `CHARLAYER.md`, `COMPILER-COMPILER.md`, `IDREF.md`, `STYLE.md`, `decision-register.md`, and `decisions-and-status.md`). All historical commits and verbatim logs remain in git history.
>
> **Status Vocabulary:** A **decided** item stays decided even when details are open (marked *details tbd*). **Proposed** means an implementer suggestion not yet accepted by the author. **Open** means a question waiting for the author's decision.

---

## Table of Contents

1. [Charter, Invariants, and Working Rules](#1-charter-invariants-and-working-rules)
2. [Target Architecture: The 3-Stage + Builder Rewrite Pipeline (R708–R724)](#2-target-architecture-the-3-stage--builder-rewrite-pipeline-r708r724)
3. [Implemented Feature Checklist (`[x]` Built & Verified Today)](#3-implemented-feature-checklist-x-built--verified-today)
4. [Open Defects & Code Fixes Register (`[ ]` Verified Bugs)](#4-open-defects--code-fixes-register--verified-bugs)
5. [Master Implementation Roadmap (Strict Dependency Order)](#5-master-implementation-roadmap-strict-dependency-order)
6. [Open Questions Waiting for the Author](#6-open-questions-waiting-for-the-author)
7. [Rejected & Superseded Decisions (Do Not Re-Litigate)](#7-rejected--superseded-decisions-do-not-re-litigate)

---

## 1. Charter, Invariants, and Working Rules

HyperBNF is not yacc with prettier syntax. It combines:

- **EBNF/ABNF/RFC-friendly productions** readable as documentation first and executable parsers second;
- **PEG-style ordered choice and recursive descent**, with union `/` where order does not matter;
- **Direct left recursion** (and tail right-recursion loop lowering) without forcing authors to hand-rewrite grammars;
- **Character, Unicode, octet, and bit-field terminals** in one unified notation;
- **Parameterised W-grammar hyperrules**, contexts, facts, set-logic combinatorics, and grammar-level rewrites (`->`, `=>`, `=>>`);
- **Target-language escape hatches ("jets", `R713`)**: `%scan{}`, `%where{}`, `%bind{}`, `%action{}`, and `%emit{}` (with `rollback{}`).

### Standing Invariants & Non-Goals

- **RFC copy-paste:** An RFC's ABNF should compile almost verbatim. Dialect spellings (`::=`, `:=`, `:` for `=` under `dialect bnf`, etc.) are accepted cleanly; where HyperBNF spells a construct differently, diagnostics name the pasted form and the HyperBNF spelling.
- **Progress invariant:** Every unbounded repetition must advance or terminate. Nullable rules in repetitions stop when an iteration consumes zero bytes (`tests/schema.sh`).
- **One language across all backends:** Every backend implements identical grammar semantics. If a backend cannot represent a construct, reject it during schema validation with a source-located error — never silently change semantics.
- **Pay only for what is used / never penalize the fast case:** Features like contexts, rewrites, overlays, or GLR must impose zero runtime or memory overhead on grammars that do not use them.
- **Correctness first, then speed (`R573`).** Correctness and standards conformance gate every speed claim (`R574`, `R578`).
- **Soft grammar size limit (`R600`):** 5,000 lines of grammar + epilogue is a **soft limit per grammar** (not a hard ceiling and not a combined total across languages).
- **Non-goals:** No `yylval`, `$1`, global `yyparse`, LR conflict declarations, or GLR purely for yacc compatibility (`$$` in `%emit` is the rule's typed return value, not yacc's).
- **Ada functional style:** Canonical guide at <https://moebiusv.github.io/ada-style-guidelines.html>.
- **Workflow rules:** No new notation built before shown and approved; abandon merged branches rather than deleting them (`R203`); fix open bugs unless pointless under the planned pipeline (`R252`); run checks after all patches are merged; keep HBNF grammars as the single source of truth across companion repos (`R572`); keep core files, tarballs, and scratch files out of the repo root.

### Backend Spectrum

- **Compiled today:** **C** (target: C99 and C++11+-clean, see Q21), **Rust**, **Zig**, **Ada**, plus **Tree-sitter** (`grammar.js`).
- **Planned compiled targets:** D, Fortran, Free Pascal, Nim, Odin, Objective-C, ATS, V.
- **Planned GC / managed targets:** Go, Java (serving Kotlin, Scala, and Clojure via the same JAR), JavaScript, C#, F#, Julia, Common Lisp, newLISP. A separate C++ backend is added only if C++ needs more than `extern "C"` header guards.

### Compiler-Compiler Completion Criteria

1. First-class source locations (start..end spans, including multi-line spans and rewrite origin chains).
2. Typed, named semantic values visible to `%action{}` and `%emit{}`.
3. Reentrant parser/scanner state (no hidden globals breaking multi-threaded callers).
4. First-class scanner modes (per-grammar whitespace, tokens, and switches).
5. Abstracted input sources (buffer, length-bounded slice, file stream, include stack).
6. Explicit, opt-in error recovery (fail-fast default; Common Lisp-style restarts opt-in).
7. Wire values as first-class typed semantic values (width, signedness, endianness, exact bit offsets).
8. One semantic model across all backends with progress invariant guaranteed.
9. Inspectable, language-neutral intermediate representation (~40 typed operations).
10. Mandatory round-trip and byte-identity verification gates.

---

## 2. Target Architecture: The 3-Stage + Builder Rewrite Pipeline (R708–R724)

**Status:** **Decided** (`R583`, `R608`, `R610`–`R618`, `R634`, `R703`, `R704`, `R708`–`R724`); **not yet built**; **details tbd**.

Today, `hbnf` runs ~32,000 lines of hand-written Ada emitters (`hbnf_c.adb` 13,122 LOC, `hbnf_ada.adb` 7,149, `hbnf_zig.adb` 6,224, `hbnf_rust.adb` 5,446, plus four wire emitters and 71 Mustache `.tmpl` files rendered by `HBNF_Template`). Every new language feature must currently be coded four separate times. The decided target architecture replaces that monolith with a uniform pipeline of **HBNF grammars with epilogues, compiled to `.o` files and linked into `hbnf`** (`R712`, `R714`, `R721`):

```text
  Source Grammar (.hbnf / .abnf / .ebnf / .ybnf)
        │
        ▼
  Stage 0/1: Front-End Readers + Analysis (R708, R722–R724)
        │  One reader grammar per BNF variant (ebnf, abnf, ybnf, hbnf, ...)
        │  + minimal epilogue linking existing Ada analysis/optimisation
        │  → Emits language-neutral IR (~40 typed operations)
        ▼
  Stage 2: Layout Transformer — layouts/<name>/ (R709)
        │  Rewrite grammar (->, =>, =>>) over the IR deciding output data shape
        │  (ast, tape, tailq, rb, custom opcode/chart layouts)
        ▼
  Stage 3: Language Transformer — languages/<lang>/ (R703–R704, R710)
        │  ONE emitter backend selects the target language's rewrite grammar
        │  + epilogue (.o), rewriting layout-shaped IR into target source text.
        │  Replaces the 71 Mustache templates (R583, R608) & 4 Ada emitters.
        │  Each language dir may also supply grammar.hbnf to parse native blocks
        │  precisely (replacing the Guess_Language keyword heuristic, R703).
        ▼
  Stage 4: Builder — builders/<name>/ (R610–R618, R634, R715, R718–R720)
        │  Emits (does not run) build + packaging infrastructure (Makefile,
        │  configure, CMake, Cargo, Ninja, Python/Node wiring & packager)
        │  driven by `build` directive and `project.conf` + `hbnfversion`.
```

### Settled Pipeline Rules vs. Details TBD

- **Primary rewrite mechanism (`R711`):** Stages 2 and 3 use the rewrite operators `->` (tree rewrite), `=>` (replace and continue), and `=>>` (replace and rewind). `%emit{}` is **not** deprecated, but stays for smaller inline value/tape work rather than driving whole backends.
- **No trust model (`R704`):** Users choose their `languages/`, `layouts/`, and `builders/` directories (installed under `/usr/share` with per-project overrides, `R617`).
- **Compiled `.o` execution (`R712`, `R721`):** Stage grammars need not run interpreted; they compile to `.o` files linked into `hbnf`. Multi-language interoperability inside `hbnf` becomes theoretically possible, though not a current goal.
- **Implementer's draft operation inventory (*details tbd*, ~40 ops):** `rule(name, type)`, `seq`, `choice(branches)` with rollback marks, `repeat(min, max)`, `lit(text, case)`, `range(set)`, `call(rule, args)`, `ahead(not/and)`, `except`, `set_field(path)`, `list_push`, `ctx_add/has/mark/reset`, `fact_put/get`, `rewrite(template, restart|continue)`, `emit`, `where`, `bind`, `action`, `scan`, `fail(expected)`, `skip_ws`, `col_test`, plus type constructors `struct`, `enum`, `list`, `scalar`, `alias` with `field` and `variant`.
- **Implementer's proposals (*NOT decided*):** C-ABI callbacks (`hb_lang_info`/`begin`/`op`/`end`), `dlopen` vs. static link of `languages/*/language.o`, exact filenames inside `languages/<lang>/` (`grammar.hbnf`, `lower.hbnf`, `epilogue.c`, `build.hbnf`).
- **Details TBD:** Exact IR op list & typing; whether Stage 2 outputs the same IR format or a specialized one (`R714`); whether `builders/` reads the same IR (`R716`); whether language-specific layouts/builders nest under `languages/` (`R614`); whether `ast` and `tape` become `layouts/` directories; packaging command format for compiled and interpreted languages (`R718`, `R719`).

### Side-Branch Reconciliation

| Branch | Tip | Status & Disposition |
|---|---|---|
| `main` / `origin/main` | `35603f4` | **Canonical baseline.** |
| `silentpc/parse-no-copy` | `8c7d594` | **Clean cherry-pick (+1/-4, zero overlap).** Avoids stack copy via `Rebase` in generated Ada `Parse_Text` when `Text'First = 1`. |
| `layout-backend` (`origin/layout-backend` + local `0f869a2`) | `0f869a2` | **Architectural prototype — do NOT blindly merge into `main`.** Adds `hbnf_layout.adb` (786 LOC), `--target=svg`/`c-tables`, `%role`/`%title`/`%TARGET{}`, Mustache arithmetic `{{(a+b*2)}}` & conditionals `{{#(w>1)}}`, `examples/pdp64`, and `-v`/`--version`. Extending Mustache collides directly with `R583` & `R708`–`R724` (retiring Mustache in favor of rewrite grammars). Harvest `-v/--version` and the bit-layout annotations (`%role`, `%title`) cleanly into the rewrite-based `layouts/` design in Phase 4, and keep the 4 real findings from `examples/c-blocks` tracked in §4. |

---

## 3. Implemented Feature Checklist (`[x]` Built & Verified Today)

Every item below is **verified present on `main` (`35603f4`)**. Items that remain partial or C-only are explicitly tagged.

### 3.1 Grammar Notation, Dialects & Core Engine

- [x] **Multi-dialect reader** (`--dialect=bnf|ebnf|abnf|ybnf|hbnf` and `dialect` directive): BNF, EBNF, ABNF (RFC 5234 / 7405), YBNF (yacc), and HyperBNF in one Ada front end (`hbnf_grammar.adb`).
- [x] **Rule definition operators (`R376`):** `=` ordinary rule, `:=` parameterised hyperrule, `::=` domain/metarule (all-equal alias `::=`/`:=`/`:`/`=` preserved under `dialect bnf`).
- [x] **Alternation & choice:** Ordered choice `|`, unordered union `/` (with `--lint` flagging `|` eligible for `/`), and ABNF incremental alternatives `=/`; later `=` overrides earlier definitions.
- [x] **Include-once & modular grammars:** `include "file"` (read once), overrides, standard character libraries `grammars/ascii.hbnf` and `grammars/common.hbnf` (RFC 5234 App B.1 classes + `CRLF`).
- [x] **Character & numeric terminals:** `%b`/`%d`/`%o`/`%u`/`%x`, dotted concatenation (`%d13.10`), code-point ranges (`'a'-'z'`, `%x20-10FFFF`), `'c'` character literals, `'\'` unescaped backslash (`§26/2`), C numeric literals, `i"..."` (case-insensitive), `s"..."` (case-sensitive), `r"..."` (regex strings), full UTF-8 decoding with overlong/surrogate/out-of-range rejection (`tests/utf8.sh`).
- [x] **Repetition, negation & lists:** `n*m x`, `*x`, `1*x`, `[ x ]` optionals, `n#m x` comma-separated lists (`tests/commalist.sh`), negation `~class`, token/phrase subtraction `a - b` (including literal operand `§26/14`).
- [x] **Lookaheads & anchors:** Positive `&x`, negative `!x`, lookaheads over sequences (`!( a b )`, `§26/3`), lookahead `Iter` scanners across all 4 backends (`§26/22, 29`, `tests/scanlook.sh`), `bol` and `eol` zero-width anchors, `where (col ...)` 0-based column predicates across all 4 backends (`tests/column.sh`).
- [x] **Whitespace & visibility:** `whitespace ws` / `whitespace none`, `sensitivity string %i|%s`, `hidden` directive over both text and structure-building rules (`§26/4, 5`, `tests/hidden.sh`), user `ws` override fix (`R676`).
- [x] **Recursion & operator ladders:** Direct left recursion (all 4 backends), tail right-recursion lowered to loops (`2740eed`), operator-precedence ladder fast path (`--no-ladder`, C), shared-beginning factoring (`HBNF_Lookahead.Factor`, `--no-factor`).
- [x] **Parameterised W-grammar hyperrules:** Rule parameters, bounded domains (`binary(N in 1..17)`), pattern arguments (`phrases("SIZE" "ERROR")`), literal join (`"END-" + K`), `%num` / `%spaces N` / `%col` indentation & column arithmetic (YAML/Markdown), `%start` root pinning, `<prose-val>` placeholders.
- [x] **Back-references & up-references:** `x as K` capture, `$K` match (preserving case-sensitivity of captured element, `§26/24`), `$K^` and `$K^R` up-references, cross-alternative group captures (`§26/25`), frame creation on root rule (`§26/55`).
- [x] **Islands & grammar switching (Phase 1):** `include "file" as x`, scoped `x.rule`, explicit host escape `^.rule` / `^.^.rule` / `^.sql.rule` (`tests/upscope.sh`), lookaheads on scoped names (`§26/58`), hyperrules inside guests (`§26/27`), and `=> grammar(x)` Phase 1 (whitespace-rule switching across all 4 backends).
- [x] **Contexts & Facts:** `context`, `x in S` / `x not in S` (chained tests `x in X not in Z`, written sets `x in ("a" "b")`; legacy `?`/`?!` refused per `R647`), `%bind`, `%scope`, `=> set += tag` / `-= tag`, and rule facts `=> tag.attr = tag2` across all 4 backends (`R686`, `R690`, `R698`).
- [x] **Set-logic & combinatorics (`R640`–`R689`):** `one of ( ... )` (preserving written order while lifting prefix-shadowed literals, `R670`), `all of`, `some of`, `any of`, `( ... ) choose k`, `( ... ) permute k`, `C(S, k)`/`P(S, k)`/`Cr`/`Pr`, `a intersect b`, with arbitrary member counts (>30, `R689`) across all 4 backends (`choose ... with replacement` is C-only).
- [x] **Rewrites (`R624`, `R693`, `R698`):** Tree rewrite `-> template`, inline continue rewrite `=> template` (C continues in-place; Rust/Zig/Ada restart from byte 0), full rewind rewrite `=>> template`, `hidden`/`hiding` blue-paint non-self-expansion (`R694`, C-only), template functions (`R691`, C-only), and rewrite-chain error origin stacks (`R665`, `R670`, C-only).
- [x] **Target-language jets (`R699`–`R702`, `R713`):** `%scan{}`, `%where{}`, `%bind{}`, `%action{}`, `%emit{}` + typed rule heads `name :: Type = ...` + `rollback{}`, preamble `{ }` and epilogue `{ }`, emitted as-is in all 4 backends.
- [x] **Local ambiguity & config modes (C):** Local single-sequence `--forks` (`tests/forks.sh`), `statements` (brace-counted statement-at-a-time parsing), `macros <rule>` (`$name` expansion for config statements), keyword tables, `prefix` / `prefix none`.

### 3.2 Wire & Binary Layer (`WIRE.md`)

- [x] **Fixed & variable bit fields:** `name:N`, signed `name:Ns`, explicit bit offsets `version@0:4`, dynamic widths `name:[expr]`, `*u8` octet payloads, guards `?( expr )`, enum literals `"icmp"@1`.
- [x] **Unified text + bit rules:** `bitsof` bridging text syntax and binary layouts in one grammar, `--root` on bit-only grammars (`§26/69`).
- [x] **4-backend binary readers & writers:** Generated readers and serializers in C, Rust, Zig, and Ada (`hbnf_wire-{c,rust,zig,ada_lang}.adb`); `%emit` on write (checksums, C).

### 3.3 Backends, Layouts, Tooling & Runtime

- [x] **Single library + thin CLI:** `libhbnf` static Ada library (`libhbnf.gpr`) + `hbnf` CLI (`hbnf.adb`), zero external dependencies outside the GNAT runtime (`HBNF_Template` built-in Mustache engine replaced external `mustache-ada`).
- [x] **Five emitters:** C (warning-free under `-Wextra -Werror` on gcc and clang, `35603f4`), Rust (`-D warnings` clean except `§26/20`), Zig, Ada, and Tree-sitter (`grammar.js`).
- [x] **Output layouts:** `ast` (default typed tree across all 4 backends; compact overlaid nodes + arena unwind in C, `§26/62`), `tape` (64-bit flat word tape, `runtime/hbnf_tape.h`, including lookahead rollback `§26/17, 63` and rewrites `R629–R630`, C-only), `tailq` and `rb` (BSD `<sys/queue.h>`/`<sys/tree.h>`, C-only).
- [x] **Serialization & tree tools:** `--idref` flat id-referenced C wire serializer + single-pass decoder (`serialize_tree` / `decode_<rule>`), `--writer` whole-document pretty-printer, `--ast-tools` (`dump_<root>` fixed to 16-bit kinds `§26/61`), `--views`, `--paths`, SSE2 ASCII fast scans.

### 3.4 Shipped Corpora, Conformance & Benchmarks

- [x] **Data & markup formats:** JSON (14–17 rules, diff-tested vs Python `json`), TOML 1.0 (45–46 rules, 208/208 `toml-test` + `tomllib`), YAML 1.2 (308/308 valid, 89/94 invalid + PyYAML), XML 1.0 conforming (34/34 conformance suite, C), HTML (vs `html5lib`), CSS Syntax 3 + Selectors 4 (vs `tinycss2`), Markdown→Typst (`corpus/markdown`), Mustache (`corpus/mustache`), GraphQL Oct 2021 (54 rules, 4 backends), SGML ISO 8879 (`corpus/sgml`).
- [x] **Programming languages & shells:** C family (`c79` vs UNIX/32V, `c89`, `c99`, `pcc99`, `gnu99`, `c11` vs `gcc -fsyntax-only` & SQLite amalgamation), C preprocessor (`corpus/c/cpp.hbnf` + `cpp-gnu.hbnf`: `#`, `##`, `__VA_ARGS__`, `__VA_OPT__`, `#if`/`#elif`, `#include`/`#include_next`/`#import`/`#embed`, `#pragma once`, `_Pragma`, `#line`, digraphs/trigraphs/splices, 385/565 `gcc.dg/cpp` identical to GCC 16.2, 1,246 checks in `tests/cpp.sh`), COBOL free-format (0 NIST failures, 2 GnuCOBOL scan gaps), COBOL fixed-format (`cobol-fixed.hbnf`, 4 backends, 1 NIST fixed gap `NC205A`), COBOL first-slice `COPY`/`REPLACE` (`cobol-copy.hbnf`, C-only, 17 tests), JavaScript ES2023 (151 rules vs V8/`test262`), ALGOL 60 (47 rules), POSIX shell (vs `dash`).
- [x] **Protocols, utilities & daemons:** RFC 3986, 5234, 5322, 9112; BIP-39 (10 word lists); Bech32/Bech32m; ZNC log transducer (`corpus/znclog`, 30,000 fuzz cases); 9 OpenBSD daemon `obconf` grammars (`bgpd`, `httpd`, `ldpd`, `ntpd`, `ospfd`, `pfctl`, `relayd`, `smtpd`, `vmctl`) with byte-identity `parse.y` tests and FFI bindings (`bindings/`).
- [x] **Benchmark & packaging suites:** `bench/` scripts (`libs.sh`, `cspeed.sh`, `run.sh`, `notation.sh`, `tokens.sh`, `xml-conformance.sh`, `update-docs.sh`), Docker `ada-toolchain` container, Alpine packaging rules.

### 3.5 Backend Feature Parity Matrix (`main` `35603f4`)

| Capability | C | Rust | Zig | Ada | Tree-sitter | Notes |
|---|:---:|:---:|:---:|:---:|:---:|---|
| Core ABNF/EBNF/BNF/YBNF, char rules, UTF-8, `a - b` | Yes | Yes | Yes | Yes | Partial | TS drops lookaheads & bit fields |
| Direct LR & tail right recursion (`2740eed`) | Yes | Yes | Yes | Yes | Yes (LR) | Indirect LR refused everywhere (`R168`) |
| Shared-beginning factoring (`Factor`) | Yes | Yes | Yes | Yes | N/A | Off on first-byte dispatch / leading block (`§26/48`) |
| Operator ladder fast path (`--no-ladder`) | **Yes** | No | No | No | No | C-only |
| `where (col ...)`, `bol`/`eol`, lookahead `Iter` | Yes | Yes | Yes | Yes | No | All 4 backends |
| `as K`, `$K`, `$K^`, `$K^R`, `^.rule`, islands `as x` | Yes | Yes | Yes | Yes | Partial | Island own-`ws` & bounded `in $R` unbuilt |
| Switch `=> grammar(x)` (Phase 1: `ws` only) | Yes | Yes | Yes | Yes | Refused | Phase 2 & 3 unbuilt |
| Contexts (`in`/`not in`, `%bind`, `%scope`, `+=`/`-=`) & Facts | Yes | Yes | Yes | Yes | Dropped | Flat LIFO scopes only |
| Set-logic (`one`/`all`/`some`/`any of`, `choose`, `permute`, `intersect`) | Yes | Yes | Yes | Yes | Refused | `choose ... with replacement` C-only; Ada refuses `i"..."` in written set |
| Rewrites `=>` (continue) & `=>>` (rewind) | Yes | Restart | Restart | Restart | Refused | Rust/Zig/Ada restart from byte 0 (`O(n^2)`); `hidden`/`hiding`, template funcs, error chains C-only |
| Tree rewrite `->` | AST+tape | AST | AST* | AST | Refused | *Zig refuses `->` with contexts/frames/switches/bits |
| Jets (`%scan`, `%where`, `%bind`, `%action`, `%emit`) | Yes | Yes | Yes | Yes | Dropped | All 4 backends (`R699`–`R702`) |
| Layouts (`ast`, `tape`, `tailq`, `rb`) | All 4 | `ast` | `ast` | `ast` | N/A | `--layouts=DIR` flag dead (`hbnf.adb:283`) |
| `--forks`, `statements`, `macros`, `--views`, `--idref`, arena, SSE2 | **Yes** | No | No | No | No | C-only |
| Wire/bit rules (read & write) | Yes | Yes | Yes | Yes | Refused | `%emit` on write C-only |

---

## 4. Open Defects & Code Fixes Register (`[ ]` Verified Bugs)

Numbers like `§26/50` preserve original `CONTEXTS.md` §26 IDs cited in code comments and tests.

### 4.1 Hard Blockers (Fix First)

- [ ] **`§26/50` — Unicode range-table blowup (BLOCKS C++23 & JS):** A rule of ~700 Unicode code-point ranges followed by repetition copies the tail per branch (700×700 = 126–132 MB of C, or hangs generator on multi-char alternatives). *Fix:* Merge single-range alternatives into one range-list class in `Char_DNF` before building sequences.
- [ ] **`§26/52` — Zig exponential nesting (BLOCKS Zig on COBOL/JS/XML):** Zig backend slows ~3.5× per nesting level (`[[[[[[[[1]]]]]]]]` takes 22 s at depth 8 vs. 1 ms in C).
- [ ] **`§26/34 & 51` — Keyword word-boundary bug under `sensitivity string %i` (BLOCKS COBOL/SGML/SQL/JS):** Without naming `word` or `keywords`, letter-led literals prefix-match (`ID` matches `IDREF`, `"new"` matches `newValues`), and defining `word` without using it silently does nothing.
- [ ] **`§26/21` — C NUL truncation (BLOCKS XML/C++23/JS):** `parse_text(const char *)` truncates at embedded NUL bytes; add length-bounded `parse_text_n(const char *, size_t)` and update drivers.
- [ ] **`hbnf.adb:283` — Dead `--layouts=DIR` CLI flag:** Compares an 11-char slice against 10-char `"--layouts="`, so `--layouts=` can never match (only `$HBNF_LAYOUTS` and default work).
- [ ] **C99 & C++-clean C output (`R146`, `R147`, Q21):** Generated C currently emits C11 `_Thread_local` (3 sites in `hbnf_c.adb`), GNU extensions (`({ ... })`, `__typeof__`, `__asm__`, `MADV_POPULATE_WRITE`), and has no `-std=c99` or `g++` compile gate.

### 4.2 Engine, Scanner, and Backend Correctness Bugs

- [ ] **`§26/46` — Lookahead evaluated after whitespace skip:** Lookaheads cannot see line ends before `ws` eats them (forces JS `*inl` workaround).
- [ ] **`§26/47` — Trailing optional/repetition consumes blanks before `eol`:** `e = id *tail` followed by `eol` fails where `e = id 1*tail | id` succeeds (including C ladder optimization).
- [ ] **`§26/48` — Shared-beginning factoring turned off:** Disabled on first-byte dispatch and whenever the tail starts with a block (`eol`, `!x`, `&x`), causing repeated parses on `id ";" | id eol` and nested `A<B<C<D>>>`.
- [ ] **`§26/49` — `ws`-reachable rule with lookahead mis-checked:** Refuses `*( group )`, string literals, and `bol` in a group with a truncated error message naming no rule.
- [ ] **`§26/35` — Literal word parameter drops file `%i`:** `decl(K, P)` with `K = "ELEMENT"` fails with mixed `i"..."` error.
- [ ] **`§26/36` — Rule named `flag` silently shadows built-in `flag`** with no warning.
- [ ] **`§26/37` — Silent token-vs-phrase classification inconsistency:** A rule of only literals and token rules skips no blanks inside it, unlike the same rule with an optional/repetition.
- [ ] **`§26/38` — Pattern rule inside an island fails** (same root cause as `§26/27`).
- [ ] **`§26/39` (Ada) — Self-recursive list rule** (`x = *( "<![" x "]]>" | y )`) emits undefined `"Ignored_Type"`.
- [ ] **`§26/40` — Backend mismatch on lookahead inside `ws` repetition:** C refuses it; Rust, Zig, and Ada accept silently.
- [ ] **`§26/44` — Pattern instance with non-literal argument holding lookahead** warns "read a character at a time".
- [ ] **`§26/45` — Guest `%i` island error mis-attributed** to the `sensitivity` line instead of the missing guest hyperrule.
- [ ] **`§26/53` — `!` and `&` refuse bare code points** (`!0x7B`).
- [ ] **`§26/60` — Up-reference interaction gaps:** Up-ref + `%col`/`%num` refused; lookahead over rule using up-ref refused; root-bound guest leaks unprefixed root rule beside `^.name`; `--writer` omits up-ref `$K`.
- [ ] **`§26/7` — Pattern instance naming:** Pattern instances are named after the pattern (`marked-x42x42`) rather than the calling rule (`strong`).
- [ ] **`§26/10, 19, 20, 32` (Rust):** Rules named `body(X)` or `default` collide with `parse_body_*` / `Default::default()`; `as` captures trigger `unused_assignments` under `-D warnings`.
- [ ] **`§26/12` (Ada):** Raw TAB (`0x09`) emitted inside Ada string literal when char rule has lookahead.
- [ ] **`§26/33` (Tree-sitter):** Drops lookaheads, over-matching comments and raw text.
- [ ] **`R696` — User rule named `word` trap:** Quietly hijacks keyword matching when `word` is defined in a grammar; emit a lint warning or rename the internal hook.
- [ ] **Zig `->` tree rewrite limitation (`hbnf_zig.adb:4393`):** Refuses `->` alongside contexts, frames, switches, or bit rules, and leaks template text.
- [ ] **Ada status-return API (`R396`):** Generated Ada still raises `Parse_Error` instead of returning a status value.
- [ ] **`tests/xml-diff.sh` vs. Expat 2.7.1:** Expat 2.7.1 accepts 4 malformed XML declarations (`xml-decl-version-*`) and mutations that HBNF correctly rejects; pin oracle version or document known expat leniencies.
- [ ] **Remaining `cpp.hbnf` vs. GCC 16.2 diffs (180/565 `gcc.dg/cpp`):** Blanks inside `#` stringify of expanded empty arg, `#elifdef`/`#elifndef`, directives inside macro args, `#pragma GCC poison/dependency/system_header`, C23 `::` token, UCNs in identifiers, `#if` error wording, `-traditional-cpp`/`-C`/`-fpreprocessed`/`-ftrack-macro-expansion`/line markers.
- [ ] **`LAYOUT.md` §9 carry-over gaps:** `hbnf_compilable.adb`/`hbnf.adb` stale `"only the C backend"` error messages (lines ~1393/1397/1461/1464 & ~365/375/519/549); `hbnf_grammar.adb:13220` error list omits `key` and `generate`.

### 4.3 Code & Repository Hygiene

- [ ] Delete 4 unreferenced templates (`c_alt_atend`, `c_alt_reset`, `c_seq_kind`, `c_seq_literal`).
- [ ] Deduplicate `Class_Kind` (declared 5× across `hbnf_c.adb`, Rust, Zig, Ada instead of once in `hbnf_shape.ads`).
- [ ] Remove local absolute paths from `tests/lexer/look-ws.hbnf:4` and `corpus/c/cpp-gnu.hbnf:418`.
- [ ] Clean up `tests/consequence.sh` unused `MODE r` branch; verify `hbnf_compilable.ads:7-15` bounds comments.
- [ ] Outside repo / disk housekeeping: remove loose `hbnf-*.tar.gz` tarballs, core dumps, and 14 finished worktrees; archive loose `.txt` notes to an Attic (`R119`); fold or remove `HISTORY.draft.md`, `RESUME-9b.md`, `RESUME-9c.md`; bump Alpine `testing/hbnf/APKBUILD` pin (drop stale `mustache-ada` dep and `libhbnf-sources.patch`) and update `buildabook`.

### 4.4 Already Closed `§26` Items (Reference Only — Do Not Re-Work)

- **Fixed:** `1` (lookahead `'c'` half), `2`, `3`, `4`, `5`, `6`, `9`, `13`, `14`, `16`, `17`, `18`, `21` (UTF-8 decoder half), `22`, `23`, `24`, `25`, `27`, `28`, `29`, `34` (XML context speed), `35`/`36` (tape context marks), `37` (tape `%bind` slices), `39` (tape `%where`/`%bind` args), `43`, `55`, `56`, `57`, `58`, `59`, `61`, `63`, `65`, `66`, `69`, `R674`→`R676`, `R677`.
- **Does not reproduce / By design:** `11`, `26`, `30`, `38` (by design), `67` (needs repro grammar), `68` (prototype C bug, not HBNF).

---

## 5. Master Implementation Roadmap (Strict Dependency Order)

> **CRITICAL ARCHITECTURAL GATE (Phase 4 vs. Backend Parity):**
> Do **NOT** port remaining C-only features (GLR, `--forks`, `tape`, `tailq`/`rb`, `hidden`/`hiding`, template functions, `choose ... with replacement`, `macros`, `statements`, Ada status-return) into the 4 hand-written Ada emitters (`hbnf_{c,rust,zig,ada}.adb`) if Phase 4 (`R708`–`R724`) is coming next — that code would be thrown away immediately when `languages/` rewrite grammars replace those 32,000 lines of Ada.
>
> Choose one of two clean paths:
> - **Option A (Parser-First):** Keep C as the proving backend through Phases 0–3 to deliver complete COBOL + C++23 parsers fast, then execute Phase 4 so Rust, Zig, and Ada inherit every feature automatically through the IR + `languages/` pipeline.
> - **Option B (Pipeline-First):** Execute Phase 0 → Phase 4.1–4.4 first (freeze IR + `layouts/` + `languages/`), then build Phases 1–3 once on the unified IR so all backends stay in lockstep.

### Phase 0 — Triage, Hard Blockers & Name Mangling

1. [ ] Fix `hbnf.adb:283` (`--layouts=DIR` off-by-one slice) and cherry-pick `silentpc/parse-no-copy` (`8c7d594`) + `-v`/`--version` (`0f869a2`).
2. [ ] Fix `§26/50` (merge single-range classes in `Char_DNF` — unblocks C++23 & JS Unicode identifiers).
3. [ ] Fix `§26/52` (Zig exponential nesting).
4. [ ] Fix `§26/34 & 51` (keyword word-boundary matching under `%i` without requiring `word`).
5. [ ] Fix `§26/21` (`parse_text_n` length-bounded C entry point for embedded NULs).
6. [ ] Settle Q18–Q21 and add `-std=c99`/`-std=gnu99` and `g++` compile gates (`R146`, `R147`).
7. [ ] Implement decided name-mangling rules (`R678`–`R684`): `hyper_` default prefix for HyperBNF dialect (preserving `bnf_`/`ebnf_`/`abnf_`/`ybnf_`), dialect-prefix on output-language reserved-word fields (no refusal/underscore hacks), `-` → `_` without counter, global counter `_1`, `_2`, ... only for non-identifier chars and case-folded collisions.
8. [ ] Complete §4.3 code hygiene (stale error strings, 4 dead templates, `Class_Kind` dedup, local paths).

### Phase 1 — Islands, Switches, Scanner Fixes & Core Notation Gaps

1. [ ] **Island own-`ws` & Bounded Islands (`guest.rule in $R`):** Give guests included `as x` their own whitespace scanner, and allow parsing a captured slice `$R` with full host position mapping (unblocks HTML `<script>`/`<style>`, COBOL `EXEC SQL`/`CICS`/`PICTURE`, and XML entity replacement text `§26/41`).
2. [ ] **Switch Phase 2 & Phase 3 (`CONTEXTS` §22, `§26/31`):** Token/scalar overrides (decimal comma, per-region reserved words, `>>SOURCE FORMAT`), explicit return to host grammar, and phrase variants in `ast`/`tape`.
3. [ ] **Scanner & Factoring Fixes (`§26/46`–`49`, `§26/35`–`40`, `§26/44`–`45`, `§26/53`, `§26/60`):** Fix lookahead-before-ws, trailing-optional/eol, factoring with first-byte dispatch/blocks, and remaining §4.2 bugs.
4. [ ] **Multi-line start..end error spans (`R381`)** for unterminated blocks (`begin`/`end`, `#if`/`#endif`).
5. [ ] **Rewrite hygiene** (fresh/gensym names for macro & rewrite expansion).
6. [ ] **Remaining core notation items:**
   - `unique` / `distinct` synonyms (`R642`, `R650`) and `( a b c ) intersect ( b )` semantics (`R651`).
   - Value refinements `where (v <= 65535)` over typed scalars (`CHARLAYER` I2).
   - `charset` directive for non-UTF-8 encodings (EBCDIC CP037/CP1140, UTF-16 surrogate pairs, optional `iconv`, round-trip writing; `R28`, `R351`).
   - String slice `@Off:Len` and unit suffixes (`b`/`B`/`c`/`W`, `R350`, pending Q19).
   - `LWSP` and standard C numeric literals (`0x`/`0b`/`0o`) in `grammars/common.hbnf`; shipped decimal-money example rule.
   - Enum-typed bit fields (`sub:4 of sub-LDU-B28-1`) and `imsg` wire-protocol grammar with magic numbers (`R58`).
   - `--idref` per-type `*_find()` and `merge_*` helpers (pending §6 `--idref` open decisions).

### Phase 2 — Complete COBOL Front End (COBOL 85 / 2002 / 2014 / 2023)

1. [ ] **Fixed-format completion:** Close `NC205A` (rejoin words/numeric literals split across col 72 + col 7 `-`), 8-column tab expansion (`30WS`), indicator-column text handling.
2. [ ] **Token-stream preprocessor (`cobol-pp.hbnf`):** Operate `COPY`/`REPLACE` between *any* two text-words (not just statement boundaries), nested `COPY`, `COPY ... SUPPRESS`, `REPLACE ALSO`, per-file fixed/free stripping in source stack, strict missing-copybook errors with include-chain spans, and Compiler Directing Facility (`>>IF`, `>>ELSE`, `>>END-IF`, `>>EVALUATE`, `>>DEFINE`, `>>SET`, `>>TURN` — closes `run_fundamental-076`).
3. [ ] **Dynamic modes via Switch Phase 2:** Mid-file `>>SOURCE FORMAT FIXED|FREE`, dynamic `DECIMAL-POINT IS COMMA`, custom `CURRENCY SIGN`, per-dialect/per-division reserved-word sets.
4. [ ] **Islands:** Isolated `PICTURE` micro-grammar (full validation of `9(5)`, floating edit symbols, `S`/`V`/`P`, `N`/`U`/`E` UTF-8/float pictures, custom currency) + bounded islands for `EXEC SQL`, `EXEC CICS`, `EXEC DLI`, and JCL.
5. [ ] **Data-division facts & qualified names:** Wire level hierarchy (`01`–`49`/`66`/`77`/`88`), `PICTURE` category, `OCCURS`, and `A OF B IN C` qualification into parsing to disambiguate abbreviated combined conditions and subscripting vs. function calls.
6. [ ] **Modern dialects (2002 / 2014 / 2023):** OO COBOL (`CLASS-ID`, `INTERFACE-ID`, `FACTORY`, `OBJECT`, `METHOD-ID`, `PROPERTY`, `INVOKE`, `SELF`, `SUPER`, `TRY`/`CATCH`, parameterized classes), `FUNCTION-ID`, `DYNAMIC LENGTH`, `FLOAT-BINARY`/`DECIMAL`, `U"..."`/`B"..."`, `B-AND`/`XOR`/`B-SHIFT`, `LOCK`/`UNLOCK`, plus EBCDIC input via `charset`.

### Phase 3 — Complete C17 / C23 & C++23 Front Ends

1. [ ] **GLR / Generalized Ambiguity Resolution (`R343`, pay-only-for-what-is-used):** Required for C++ Most Vexing Parse (`T(x);`, `T a(b);`), type-id vs. expression (`sizeof`, casts, template args `foo<A(B)>`), `requires`-expressions, and SPPF merging / selective memoization on 1–3 MB preprocessed STL headers (`<ranges>`, `<algorithm>`).
2. [ ] **Indirect left recursion (`R168`):** Support mutually left-recursive Annex A declarator/expression rules.
3. [ ] **Scoped symbol-table & namespace facts:** Extend flat LIFO `context`/`facts` to named namespaces, `using namespace`, class inheritance, out-of-line `Outer<T>::Inner::f()` scope re-entry, and type vs. template vs. concept vs. namespace vs. value lookup (including C++20/23 "down with `typename`").
4. [ ] **Annex A surface notation (`R594`):** Implement `opt`, `X-seq`, `X-list` (keeping grammars close to printed ISO Annex A and within the 5,000-line soft limit, `R600`).
5. [ ] **C17 & C23 grammars** (`corpus/c/c17.hbnf`, `c23.hbnf`) + close remaining `cpp.hbnf` GCC 16.2 diffs (`#elifdef`/`#elifndef`, C23 `::`, UCNs).
6. [ ] **C++23 Preprocessor (`corpus/cpp/cpp23.hbnf`):** Phases 1–4 including raw string literals `R"d(...)d"` matched before line splicing & comment stripping, digit separators `1'000'000`, user-defined literals (`123_km`), `\N{...}`/`\u{...}` escapes, alternative tokens (`and`/`or`/`<%`/`%:%:`), module directives (`export module`, `import <h>;`), and `g++ -std=c++23` predefined/`__cpp_*` tables.
7. [ ] **C++ version grammars (`R599`, `corpus/cpp/`):** Separate front end per C++ standard through C++23 covering `>>`/`>>=`/`>>>` vs. `>=`/`<=>`, fold expressions, `[[attr]]` vs. lambdas (`[]<class T>(this auto&& self) static -> R requires C<T> {}`) vs. multidimensional `a[b, c]`, operator overloading (`operator()`, `operator[]`, `operator new[]`, `operator""_x`, `R673`), contextual keywords (`final`/`override`/`import`/`module`), coroutines, `if consteval`, `auto(x)`, and delayed class-body parsing (deferred bounded-island re-parse or GLR + post-parse disambiguation). Differential-test against `g++` and `clang++`.
8. [ ] **C compiler downstream (deferred after front ends):** Wire C grammar `%action`/`%emit` into LLVM ORC JIT & `liblld`, and optional `c79` → `facetlang`.

### Phase 4 — 3-Stage + Builder Rewrite Pipeline (`R708`–`R724`)

1. [ ] **4.1 Freeze ~40-op IR (`irops.hbnf`):** Refactor `hbnf_c.adb` into IR generation + C lowering. *Gate:* Byte-identical generated C across all `corpus/` and `tests/` grammars.
2. [ ] **4.2 Bootstrap `languages/c/`:** Write the C language transformer as rewrite rules + epilogue, compiled by HBNF's C backend to `.o` and linked statically as the bootstrap backend. *Gate:* Byte-identical generated C.
3. [ ] **4.3 Migrate `layouts/` to rewrite grammars (`R709`):** Express `ast`, `tape` (including `str`/`bool`/`flag`/fixed-width numbers), `tailq`, `rb`, and custom opcode/SVG/table layout targets (reconciling `layout-backend`'s `%role`/`%title` annotations cleanly without Mustache) as rewrite grammars over the IR.
4. [ ] **4.4 Migrate Rust, Zig, and Ada to `languages/`:** Port Rust first (smallest, 5,446 LOC), then Zig, then Ada (including status-return API `R396` and full feature parity — tape, contexts, facts, continue-`=>`, `hidden`/`hiding`, template funcs, `choose with replacement`, `macros`, `statements`, `--forks`, brace counting, wire `%emit`). Delete `hbnf_{c,rust,zig,ada}.adb`, `hbnf_wire-*.adb`, and retire the 71 `templates/*.tmpl` files (`R583`, `R608`). Replace `Guess_Language` with real target-language `grammar.hbnf` parsing (`R703`).
5. [ ] **4.5 Acceptance test — 5th language with zero Ada:** Add Go, Python, or Java strictly as a `languages/<lang>/` directory verified by corpus differential tests.
6. [ ] **4.6 Build & packaging stage (`builders/`):** Implement `build` directive, `hbnfversion`, `project.conf` grammar, `/usr/share` installation + project overrides (`R610`–`R618`, `R634`, `R715`, `R718`–`R720`), and builder grammars (`standalone`, `make`, `cmake`, `cargo`, `autoconf`, `ninja`, Python/Node wiring & packagers).
7. [ ] **4.7 Self-hosted front-end readers (`R722`–`R724`):** Replace the Ada reader (`hbnf_grammar.adb`) with per-dialect HBNF grammars (`ebnf`, `abnf`, `ybnf`, `hbnf`, etc.) + minimal epilogues linking Ada analysis/optimisation; add `--preserve` pretty-printer & historical styles.

### Phase 5 — ALGOL 68, Error Recovery, Performance, Constrained Decoding & Release

1. [ ] **ALGOL 68 grammar (`R598`):** Implement `corpus/algol68/` leveraging W-grammar hyperrules, facts, and GLR within the 5,000-line soft limit.
2. [ ] **Opt-in error recovery & Common Lisp restarts (`R450`, `RFCPLAN` step 8):** Keep fail-fast as default; add opt-in recovery/restart points (COBOL `.`/division/verb boundaries, C/C++ statement/declaration sync).
3. [ ] **XML & HTML completion:** Complete XML bounded-entity checking (`<!ENTITY e "<b>">`, `&#38;#0;`, external subset, namespaces, `§26/41`), restore XML generation on Rust/Zig/Ada (`§26/40`), wire `html-islands.hbnf` over real `corpus/js` and `corpus/css` (`§27`), close HTML `oracle-stricter/` gaps.
4. [ ] **Performance & code-size optimizations:**
   - Merge & measure `HBNF_Lookahead.Branch_First` failing-trial precheck (8.6% of XML instructions, half-done).
   - Silent variants (`§26/64`) + benchmark on XML ("readable AND fast").
   - Dead-rule and unused-token stripping (`R245`, `RFCPLAN` emit-only-used); shared per-rule save/backtrack boilerplate; reuse one list type per element type; optional as nullable pointer; variable-size choice nodes; list links in arrays (-25% JSON/TOML, -19% XML); `scan_qname` DFA fast path (4%); fuse `&legal` into scans (4.6%); move C runtime helpers into shared header; remove hidden Linux 5.14+ `MADV_POPULATE_WRITE` dependency.
   - Migrate remaining grammars from `|` to `/` where unordered (`--lint`).
   - Bench hyperrule compile-time expansion vs. runtime parameters on bounded domains.
5. [ ] **Constrained-decoding emitter (`RFCPLAN` step 14):** Export grammars for LLM token-masking decoders.
6. [ ] **Quiet benchmarks, CI & Packaging:** Run `sh bench/tokens.sh` and quiet-machine `bench/libs.sh`, `bench/cspeed.sh`, `bench/scalar.sh`, `bench/run.sh` (probe 8.4–9.6 ms before/after) → `sh bench/update-docs.sh`; add granular per-item CI reporting + s390x gdb diagnostics; organize `corpus/{ipv4,arp,ipv6,icmp,obconf}`; verify `buildabook` and harness config parsers use current HBNF without `mustache-ada`.

---

## 6. Open Questions Waiting for the Author

### A. Notation & Specification Briefings (`Q18`–`Q21`)

1. **`Q18` — Dot `.` wording (islands vs. namespaces):** Per-file namespaces are rejected (`R523`), and `.` is strictly island scope (`include ... as x`). Confirm manual wording explicitly restricts `.` to islands only.
2. **`Q19` — String/bit slice syntax:** Final spelling and argument order for string slices (`@K:N` vs. `:bits@offset`) and whether unit suffixes (`name@4B:4B` for `b`/`B`/`c`/`W`) should be built (`R350`).
3. **`Q20` — Per-function library headers:** Should generated parsers include system headers (`<zlib.h>`, `<openssl/...>`) directly or HBNF wrapper headers?
4. **`Q21` — C standard target:** Keep C99 as the stated output standard with a `-std=c99`/`-std=gnu99` CI gate and `#if __STDC_VERSION__ >= 201112L` fallback (or `#error`) for the 3 `_Thread_local` sites, or officially target C11 (`gnu11`)?

### B. Pipeline & Architecture (`ARCHITECTURE-AUDIT` Part 4, `LANGUAGES.md`)

5. Do the generated tables in `corpus/c/cpp-gnu.hbnf` and native C inside `cpp.hbnf` count toward the 5,000-line soft limit per grammar?
6. Order of work after the C preprocessor: **Option A (Parser-First: COBOL → C++23 → Pipeline)** or **Option B (Pipeline-First: IR + `layouts/` + `languages/` → COBOL → C++23)**, and order of C++ standard versions?
7. Do language-specific layouts and builders nest under `languages/<lang>/` (`R614`)?
8. Should `ast` and `tape` become `layouts/` rewrite-grammar directories alongside `tailq` and `rb`?
9. Does Stage 2 (`layouts/`) output the same IR format or a specialized IR (`R714`)?
10. Does Stage 4 (`builders/`) read the same IR as Stages 2–3 (`R716`)?
11. Should `hbnf` load `languages/` as dynamically linked `.so` (`dlopen`) for normal installs while keeping a static bootstrap build, or link `languages/*/language.o` statically at build time?

### C. Syntax & `--idref` Open Items

12. **Keyword spellings without `%` (`CONTEXTS` §10):** Which spellings replace `%label`, `%num`, `%action`, `%where`, `%bind`, `%emit`, `%scan` (if any)?
13. **Labels (`CONTEXTS` §16):** Should `name:` lines that set rule context be added?
14. **Slash `/` in `<...>` rule names (`§26/71`):** Add `/` to the characters permitted inside `<...>` names (`R606`) for names like `<pdp64/16>`?
15. **`--idref` decisions (`IDREF.md`):** Abstract `emit(type, ptr, len)` callback vs. OpenBSD `imsg`; global monotonic `objid_t` vs. per-type ID namespaces; linear `*_find()` vs. generated RB/hash; flat `struct config` vs. per-type tables.

### D. Benchmarks & XML (`TODO.md` §7)

16. Is *"fastest conforming XML parser"* the headline claim, or should tape and typed-tree timings be stated separately?
17. Should benchmarks run with Transparent Huge Pages (THP) both off and on?
18. Can the background workload on cores 0–4 be paused for one 30-minute quiet benchmark window (`libs.sh`), and is *"only XML benchmarks"* (`R577`) one-time or standing?
19. Silent variants (`§26/64`) and rewrite rules: before or after the `Branch_First` failing-trial work?
20. Which non-C backend should be restored for conforming XML first (Rust, Zig, or Ada)?

### E. Left in the Air (Low-Priority / Exploratory — Parked Until Author Decides)

- Tree-sitter parity as a long-term goal (`decisions-and-status`); DFA emission (`R127`); RB-tree vs. hash table interning (`R68`); W-grammar cycle detection / lazy instantiation; `CSTRING` stdlib sugar; railroad-diagram EBNF extensions; Ada emitted char-subtype container package; arena zeroing vs. validity bit; `hbnfconf.o` object name; `astbnf` historical demo file; external repo integrations (`soja` IRC/soju, watchers cJSON replacement, telegram parser).

---

## 7. Rejected & Superseded Decisions (Do Not Re-Litigate)

| Topic | Disposition & Decision Row |
|---|---|
| `commonconf` stdlib name | **Replaced** by `obconf.hbnf` (`R207`). |
| Per-file `.` namespaces | **Rejected** (`R523`). `.` is strictly island scope (`include ... as x`). |
| All-equal `::=` / `:=` / `:` / `=` in HyperBNF | **Replaced** (`R376`): `=` rule, `:=` hyperrule, `::=` domain; all-equal survives only under `dialect bnf`. |
| Separate `astbnf` tool | **Folded** into `hbnf` (`R40`, `R44`). |
| `name:type` rule syntax | **Rejected** (`R6`). (`:` is bit-width `ttl:8` in wire rules.) |
| Refusal messages & pointers | **Rejected** (`R470`). |
| Custom Alpine `fpc` / `odin` / `vlang` aports | **Retired** (Alpine ships them natively). |
| External `mustache-ada` dependency | **Retired** (replaced by built-in `HBNF_Template`, itself scheduled to retire in Phase 4, `R583`, `R608`). |
| `%emit` as primary backend code-gen mechanism | **Superseded** by `->`/`=>`/`=>>` rewrite grammars (`R711`; `%emit` stays for small inline values/tapes). |
| Pivot away from HBNF grammars to Python | **Rejected** (`R572`). |
| `?` / `?!` membership operators | **Replaced** by `in` / `not in` (`R647`; old spellings refused). |
| Postfix `b?` optional & infix `a & b & c` unordered | **Rejected** (`R651`, `R660`): optional stays `[b]`, unordered is `all of ( a b c )`. |
| Removal of the term "jets" (`R352`) | **Withdrawn** (`R713`): "jets" stays as a term of art. |
| IMP72 as an HBNF corpus target | **Cancelled** (`corpus/imp72/README.md`): IMP72 gets its own compiler. |
