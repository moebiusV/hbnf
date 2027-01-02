# HyperBNF — Unified Engine Architecture & Implementation Roadmap

> **Baseline:** `main` (`1bcc19d`) · **Scope:** This document is the single authoritative roadmap for **HyperBNF the language and generator** (`libhbnf`, `hbnf`, IR, layouts, backends, builders, and engine defects).
>
> **Companion Indexes (Kept Strictly Separate):**
> - **Already Implemented Features:** [`IMPLEMENTED.md`](IMPLEMENTED.md) — grand unified `[x]` checklist of built features, backend parity matrix, and shipped corpora.
> - **Grammar-Specific Plans:** [`corpus/PLAN.md`](corpus/PLAN.md) (data/markup/RFC/wire grammars), [`corpus/cobol/PLAN.md`](corpus/cobol/PLAN.md), [`corpus/c/PLAN.md`](corpus/c/PLAN.md), [`corpus/cpp/PLAN.md`](corpus/cpp/PLAN.md), [`corpus/algol68/PLAN.md`](corpus/algol68/PLAN.md).
> - **Documentation (Not Roadmap):** [`README.md`](README.md), [`TUTORIAL.md`](TUTORIAL.md), [`REFERENCE.md`](REFERENCE.md), [`WIRE.md`](WIRE.md), [`WHY.md`](WHY.md), [`METAHISTORY.md`](METAHISTORY.md), [`HYPERHISTORY.md`](HYPERHISTORY.md), [`METACOMPILERS.md`](METACOMPILERS.md), [`USENIXSUBMISSION-v2.md`](USENIXSUBMISSION-v2.md), [`USENIXSUBMISSION.md`](USENIXSUBMISSION.md) *(v1 snapshot)*, [`obconf.md`](obconf.md).
>
> **Status Vocabulary:** A **decided** item stays decided even when details are open (marked *details tbd*). **Proposed** means an implementer suggestion not yet accepted by the author. **Open** means a question waiting for the author's decision.

---

## Table of Contents

1. [Charter, Invariants, and Working Rules](#1-charter-invariants-and-working-rules)
2. [Target Architecture: The 3-Stage + Builder Rewrite Pipeline (R708–R724)](#2-target-architecture-the-3-stage--builder-rewrite-pipeline-r708r724)
3. [Open Engine Defects & Hygiene (`[ ]` Verified Bugs)](#3-open-engine-defects--hygiene--verified-bugs)
4. [Master Engine Implementation Roadmap (Strict Dependency Order)](#4-master-engine-implementation-roadmap-strict-dependency-order)
5. [Open Questions Waiting for the Author](#5-open-questions-waiting-for-the-author)
6. [Rejected & Superseded Decisions (Do Not Re-Litigate)](#6-rejected--superseded-decisions-do-not-re-litigate)

---

## 1. Charter, Invariants, and Working Rules

HyperBNF is not yacc with prettier syntax. It combines EBNF/ABNF/RFC-readable productions, PEG ordered choice + unordered union `/`, direct left recursion (and tail right-recursion loops), unified character/Unicode/octet/bit-field terminals, parameterised W-grammar hyperrules, contexts/facts, set-logic combinatorics, grammar-level rewrites (`->`, `->>`, `=>`, `=>>`), and target-language escape hatches ("jets", `R713`: `%scan{}`, `%where{}`, `%bind{}`, `%action{}`, `%emit{}` + `rollback{}`).

### Standing Invariants & Non-Goals

- **RFC copy-paste:** An RFC's ABNF should compile almost verbatim. Dialect spellings (`::=`, `:=`, `:` for `=` under `dialect bnf`, etc.) are accepted cleanly; where HyperBNF spells a construct differently, diagnostics name the pasted form and the HyperBNF spelling.
- **Progress invariant:** Every unbounded repetition must advance or terminate. Nullable rules in repetitions stop when an iteration consumes zero bytes (`tests/schema.sh`).
- **One language across all backends:** Every backend implements identical grammar semantics. If a backend cannot represent a construct, reject it during schema validation with a source-located diagnostic — never silently alter semantics.
- **Pay only for what is used / never penalize the fast case:** Contexts, rewrites, overlays, or GLR must impose zero runtime or memory overhead on grammars that do not use them.
- **Correctness first, then speed (`R573`).** Conformance gates every speed claim (`R574`, `R578`).
- **Soft grammar size limit (`R600`):** 5,000 lines of grammar + epilogue is a **soft limit per grammar**, not a hard ceiling and not a combined total.
- **Non-goals:** No `yylval`, `$1`, global `yyparse`, LR conflict declarations, or GLR purely for yacc compatibility (`$$` in `%emit` is the rule's typed return value, not yacc's).
- **The C that hbnf writes (the author, 2026-12-26):** it uses skalibs as much as it can, and has no function, idiom or construct that Theo de Raadt or djb would disapprove of or forbid, in string handling, allocation and the rest.  Done: rewrite, context, frame, statement and writer code allocates through `runtime/hbnf_skalibs.c` (vendored, no `-lskarnet`).  So does the native code of `corpus/c/cpp.hbnf`, the `pp` drivers and the make builder.  Not done: the arena and string scratch check a plain `malloc`/`realloc` of their own, the writer and the bit emitter report a failed `malloc` in their own way.  A user's own code may call what it likes; hbnf's grammars and the C beside them do not call `strcpy`, `strcat`, `sprintf` or `gets` (the author, 2026-12-27).
- **Preprocessing (the author, 2026-12-26):** C that hbnf writes from its own tree needs no preprocessor run, unless boilerplate `#include` lines are emitted.
- **Ada functional style:** Canonical guide at <https://moebiusv.github.io/ada-style-guidelines.html>.
- **Workflow rules:** No new notation built before shown and approved; abandon merged branches rather than deleting them (`R203`); fix open bugs unless pointless under the planned pipeline (`R252`); run checks after all patches are merged; keep HBNF grammars as the single source of truth across companion repos (`R572`); keep core files, tarballs, and scratch files out of the repo root.

### Backend Spectrum

- **Compiled today:** **C** (target: C99 and C++11+-clean, see Q21), **Rust**, **Zig**, **Ada**, plus **Tree-sitter** (`grammar.js`).
- **Planned compiled targets:** D, Fortran, Free Pascal, Nim, Odin, Objective-C, ATS, V.
- **No new backend until the move to `languages/` over the IR ops is finished** (the author, 2026-12-28): 3.3 comes first, then new languages as `languages/<lang>/` directories.  That move also comes before the new wire syntax (`WIRE.md`).
- **Planned GC / managed targets:** Go, Java (serving Kotlin, Scala, and Clojure via the same JAR), JavaScript, C#, F#, Julia, Common Lisp, newLISP. A separate C++ backend is added only if C++ needs more than `extern "C"` header guards.

### Compiler-Compiler Completion Criteria

1. First-class source locations (start..end spans, including multi-line spans and rewrite origin chains).
2. Typed, named semantic values visible to `%action{}` and `%emit{}`.
3. Reentrant parser/scanner state (no hidden globals breaking multi-threaded callers).
4. First-class scanner modes (per-grammar whitespace, code pages, tokens, and switches).
5. Abstracted input sources (buffer, length-bounded slice, file stream, include stack).
6. Explicit, opt-in error recovery (fail-fast default; Common Lisp-style restarts opt-in).
7. Wire values as first-class typed semantic values (width, signedness, endianness, exact bit offsets).
8. One semantic model across all backends with progress invariant guaranteed.
9. Inspectable, language-neutral intermediate representation (flexible typed operation set; ~40 ops initial draft, varied as needed).
10. Mandatory round-trip and byte-identity verification gates.

---

## 2. Target Architecture: The 3-Stage + Builder Rewrite Pipeline (R708–R724)

**Status:** **Decided** (`R583`, `R608`, `R610`–`R618`, `R634`, `R703`, `R704`, `R708`–`R724`; **2026-12-10 refinement:** keep Core C4 as a sister language until `layouts/` and `languages/` are built over the flexible Parser IR, then insert Core C4 between them as Tier-2 AST and default jet language); **in progress** (Tier-1 IR dumps 373 grammars; `layouts/ast/`, `languages/rust/`, and `builders/make/` are built; parser-shaper migration into `languages/rust/` is underway); **details tbd**.

Today, `hbnf` runs ~32,000 lines of hand-written Ada emitters (`hbnf_c.adb` 13,122 LOC, `hbnf_ada.adb` 7,149, `hbnf_zig.adb` 6,224, `hbnf_rust.adb` 5,446, plus four wire emitters and 71 Mustache `.tmpl` files rendered by `HBNF_Template`). Every new language feature must currently be coded four separate times, and raw C jets (`cpp.hbnf`, `xml.hbnf`, `cobol-copy.hbnf`, `corpus/lisp/*.hbnf`) stay C-only. The decided target architecture replaces that monolith with a uniform pipeline of **HBNF grammars with epilogues, compiled to `.o` files and linked into `hbnf`** (`R712`, `R714`, `R721`):

```text
  Source Grammar (.hbnf / .abnf / .ebnf / .ybnf)
        │
        ▼
  Stage 0/1: Front-End Readers + Analysis (R708, R722–R724)
        │  One reader grammar per BNF variant (ebnf, abnf, ybnf, hbnf, ...)
        │  + minimal epilogue linking existing Ada analysis/optimisation
        │  → Emits Tier-1 Parser IR (flexible typed operation set; ~40 ops initial draft)
        ▼
  Stage 2: Layout Transformer — layouts/<name>/ (R709)
        │  Rewrite grammar (->, =>, =>>) over Tier-1 IR deciding output data shape
        │  (ast, tape, tailq, rb, custom opcode/chart layouts)
        ▼
  Stage 3: Language Transformer — languages/<lang>/ (R703–R704, R710)
        │  ONE emitter backend selects the target language's rewrite grammar
        │  + epilogue (.o), rewriting layout-shaped Parser IR into target source text
        │  (C99/C++, Rust, Zig, Ada, Go, ..., plus C4 as a sister language).
        │  Replaces the 71 Mustache templates (R583, R608) & 4 Ada emitters.
        │  Each language dir may also supply grammar.hbnf to parse native blocks
        │  precisely (replacing the Guess_Language keyword heuristic, R703).
        ▼
  [Post-Stage-3 Insertion: Core C4 (C4) Tier-2 AST & Default Jets]
        │  Once `layouts/` and `languages/` are proven over Parser IR, insert
        │  Core C4 (`moebiusV/c4`, `spec/c4-v4.md`) cleanly between Stage 2
        │  and Stage 3: Parser IR lowers ONCE into the Core C4 AST, and Core C4
        │  becomes the portable default jet language (`%emit`, `%where`, `%bind`,
        │  `%action`, `%scan`), while `language C` stays opt-in for OS/kernel glue.
        ▼
  Stage 4: Builder — builders/<name>/ (R610–R618, R634, R715, R718–R720)
        │  Emits (does not run) build + packaging infrastructure (Makefile,
        │  configure, CMake, Cargo, Ninja, Python/Node wiring & packager)
        │  driven by `build` directive and `project.conf` + `hbnfversion`.
```

### Settled Pipeline Rules vs. Details TBD

- **Core C4 sister-language staging & C-evolution rule (2026-12-10):** Treat C4 as an evolution of C — start from standard C (and `corpus/c/c99.hbnf`) and modify incrementally to fit `moebiusV/c4` (`spec/c4-v4.md`: *"Standard C except where C4 says otherwise"*). Leave Core C4 as a **sister language** (`languages/c4/`) while HBNF finishes its Parser IR, `layouts/`, and `languages/` rewrite backends; once those are in place, inserting Core C4 between layout-shaped Parser IR and target languages drops in cleanly without blocking HBNF's Phase 3 rewrite milestone. Start with the ~20 core constructs HBNF parsers and wire codecs actually need (`define`/`fn`, `struct`, `tunion`, `let`/`var`, explicit slices, `if`/`match`, `while`/`loop`, labelled blocks, integer/bit/`be`/`le`/`packed`/`view` ops, arena handles) rather than waiting for 100% of full C4.
- **Primary rewrite mechanism (`R711`):** Stages 2 and 3 (and the later Core C4 Tier-2 stage) use `->`, `->>`, `=>`, and `=>>`. `%emit{}` is **not** deprecated, but stays for smaller inline value/tape work rather than driving whole backends.
- **No trust model (`R704`):** Users choose their `languages/`, `layouts/`, and `builders/` directories (installed under `/usr/share` with per-project overrides, `R617`).
- **Compiled `.o` execution (`R712`, `R721`):** Stage grammars need not run interpreted; they compile to `.o` files linked into `hbnf`.
- **Implementer's draft IR operation inventory (*details tbd*; flexible count — ~40 ops initial draft, varied as needed):** `rule(name, type)`, `seq`, `choice(branches)` with rollback marks, `repeat(min, max)`, `lit(text, case)`, `range(set)`, `call(rule, args)`, `ahead(not/and)`, `except`, `set_field(path)`, `list_push`, `ctx_add/has/mark/reset`, `scope_exit` (committed-exit enumeration), `fact_put/get/inc` (trail-backed counters), `rewrite(template, restart|continue)`, `emit`, `where`, `bind`, `action`, `scan`, `fail(expected)`, `skip_ws`, `col_test`, plus type constructors `struct`, `enum`, `list`, `scalar`, `alias` with `field` and `variant`.
- **Implementer's proposals (*NOT decided*):** C-ABI callbacks (`hb_lang_info`/`begin`/`op`/`end`), `dlopen` vs. static link of `languages/*/language.o`, exact filenames inside `languages/<lang>/` (`grammar.hbnf`, `lower.hbnf`, `epilogue.c`, `build.hbnf`).
- **Details TBD:** Exact IR op list & typing; whether Stage 2 outputs the same IR format or a specialized one (`R714`); whether `builders/` reads the same IR (`R716`); whether language-specific layouts/builders nest under `languages/` (`R614`); whether `ast` and `tape` become `layouts/` directories; packaging command format for compiled and interpreted languages (`R718`, `R719`).

### Side-Branch Reconciliation

| Branch | Tip | Disposition |
|---|---|---|
| `main` / `origin/main` | `0390be6` | **Canonical baseline.** |
| `parse-no-copy` | `8c7d594` | **Clean cherry-pick (+1/-4, zero overlap).** Avoids stack copy via `Rebase` in generated Ada `Parse_Text` when `Text'First = 1`. |
| `layout-backend` (`origin/layout-backend` + local `0f869a2`) | `0f869a2` | **Architectural prototype — do NOT blindly merge into `main`.** Adds `hbnf_layout.adb`, `--target=svg`/`c-tables`, `%role`/`%title`/`%TARGET{}`, Mustache arithmetic `{{(a+b*2)}}` / conditionals `{{#(w>1)}}`, and `-v`/`--version`. Extending Mustache collides with `R583` & `R708`–`R724`. Harvest `-v/--version` and `%role`/`%title` annotations into the rewrite-based `layouts/` stage in Phase 3. |

---

## 3. Open Engine Defects & Hygiene (`[ ]` Verified Bugs)

Numbers like `§26/50` preserve historical section IDs cited in code comments and tests.

### 3.1 Hard Blockers (Fix First)

- [x] **A rule named `node` makes the generated C declare `node_kind_t` twice (2026-12-23):** the enum of the alternatives of the rule `node` (`<rule>_kind_t`) and the fixed `node_kind_t` of the visit and map functions have the same name; the C does not compile.  Found by the layout grammar `layouts/nocompact` (a rewrite gives the rule a kind), which is why the rules of the IR grammar are called `form`.  Repaired 2027-01-01: the rule's enum is `node_alt_kind_t`, and `node_kind_t` stays (`tests/names/node.hbnf`).  A `word` rule that builds a structure, which generated C that did not compile, is repaired too (`tests/names/word.hbnf`).

- [x] **`§26/52` — Zig exponential nesting:** Zig backend slows ~3.5× per nesting level (`[[[[[[[[1]]]]]]]]` takes 22 s at depth 8 vs. 1 ms in C).  Fixed 2026-12-12 (`tests/zignest.sh`, Zig only; found with the JavaScript grammar, `x = [[[[1]]]];`: 14, 11, 52, 757 ms at depths 2, 4, 6, 8, about 3.8× a level, where C stays at 3 ms to depth 20).  Cause: `HBNF_Lookahead.Factor` reads alternatives that begin alike once, as C and Rust and Ada do, but the Zig emitter switched it off for a rule that owns boxes (one in a cycle: `Has_Back`), because its reset between the alternatives of a shared beginning freed the rule whole; so `conditional = short "?" assignment ":" assignment | short` read `short` twice at every level, 2^depth.  Now what a failed rest boxed is freed one field at a time (`if (r.f) |c_| { deinit_X(c_, p.alloc); p.alloc.destroy(c_); } r.f = null;`) and the beginning is read once: JS depth 8 is 21 ms, 24 is 13 ms; the small `cond` grammar of the test, depth 26, 12 ms (the old build: over 6 s).  The test also runs ten inputs under Zig's leak-checking allocator.
- [x] **`§26/34 & 51` — Keyword word-boundary bug under `sensitivity string %i`:** **Done 2026-12-12 (the author chose option c; measured first, then built in C, Rust, Zig and Ada; `tests/boundary.sh`):** a letter-led literal of two or more characters in a phrase rule is a whole word (no letter, digit or `_` follows it), by default, in every notation; token rules, one-letter literals and grammars with no `whitespace` (an RFC's ABNF) are as before, and `word`/`atom`/`keywords` grammars keep their own matching.  The measurement: of 331 grammars 17 generate different C (`corpus/sgml/sgml.hbnf` and two SGML experiments, the rest small test grammars), none of the large corpus grammars (C, JS, COBOL, HTML, CSS, JSON, TOML, YAML, Lisp), and the one suite whose output moved is `wire`'s `mnemonic`, whose misspelt BIP-39 word is now refused where it begins, listing the words that could stand there, not after a valid word it begins with.  The original text follows.  Without naming `word` or `keywords`, letter-led literals prefix-match (`ID` matches `IDREF`, `"new"` matches `newValues`), and defining `word` without using it silently does nothing.

### 3.2 Engine, Scanner, and Backend Correctness Bugs

- [x] **Word boundary asked after a literal that does not end in a word character** (found 2026-12-26).  `Keyword_Literal` and `Boundary_Literal` (`hbnf_grammar.adb`) look only at the first character, so under `whitespace ws`, `a = "x<" name` does not read `x<K`, and `"x " name` does not read `x K`.  `"<" name` does.  Fixed 2027-01-01 (`tests/boundary/glue.hbnf`): the last character counts too, and a non-ASCII one is part of a word.
- [x] **`§26/46` — Lookahead evaluated after whitespace skip** (cannot see line ends before `ws` eats them).  Fixed 2026-12-12 in C, Rust, Zig and Ada (`tests/blanks/eol.hbnf`): in a phrase rule a lookahead is tested where the element before it ended and, if blanks stood there, after them too (the skip is a fold the lookahead can open); `&x` holds if x matches at either place, `!x` only if it matches at neither.
- [x] **`§26/47` — Trailing optional/repetition consumes blanks before `eol`** (breaks `id *tail` + `eol`, including C ladder).  Fixed 2026-12-12 in C, Rust, Zig and Ada (`tests/blanks/trail.hbnf`): a rule that is one repetition that may be empty (`*x`, `[ x ]`) skips blanks inside, before each item, and puts the position back where none comes; the skip before the call, which stayed when the list was empty, is no longer made.
- [ ] **`§26/48` — Shared-beginning factoring turned off** on first-byte dispatch and whenever the tail starts with a block (`eol`, `!x`, `&x`).  The block half is fixed 2026-12-12 in `hbnf_lookahead.adb` (all backends use it; `tests/factor/ladder-look.hbnf`): only a block that reads the span of the element before it (`as`, `in`, `%where`, ...) cuts the shared head; `eol`, `bol`, `!x` and `&x` begin what follows.  Still open: the first-byte dispatch half (`Enable => not Dispatch` in `hbnf_c.adb`): the branches that dispatch to one byte could be factored among themselves.
- [x] **`§26/49` — `ws`-reachable rule with lookahead mis-checked** (refuses `*( group )`, string literals, `bol` in group, truncated error).  Fixed 2026-12-12 (`tests/wslook/repeat.hbnf`, four backends): the whitespace rule and the rules it reaches are scanned and skip nothing, so they are read as text with a lookahead (`!x`, `&x`) or `bol`/`eol` anywhere, in a repeated group too (`block = "/*" *( !"*/" any ) "*/"`), and alternatives that begin with different literals (`"/*"` and `"//"`) are no longer taken for a choice that could match both.
- [x] **`§26/35` — Literal word parameter drops file `%i`.**  Does not reproduce (2026-12-12: `kw("select")` under `sensitivity string %i` reads `select`, `SELECT`, `Select`).
- [x] **`§26/36` — Rule named `flag` silently shadows built-in `flag`:** a rule named `flag` or `bool` is the grammar's own, renamed `flag-rule` with a warning, as a structure-building one already was (`tests/textwarn.sh`); `grammars/obconf_relayd.hbnf` has one.
- [x] **`§26/37` — Silent token-vs-phrase classification inconsistency** (literals + token rules skip no internal blanks unless an optional/repetition is present).  Done 2026-12-12 (the author: options are tokens too, a way to say otherwise: `phrase NAME ...` and `ws` as an element; `tests/phrase.sh`, four backends): a rule of only plain text with an option, a group or a repetition of a group is a token, as it is without one.  Only two grammars in the repository change (tests/pattern/nocase and ok_forms: rules like `wrap(2*( "k" ))` are strings now); none in `grammars/` or `corpus/`.  Then `a + b` (the author, 2026-12-12), built the same day (`tests/phrase/glue.hbnf`, four backends): nothing is skipped between a literal or a rule name and the one before it, in an ordinary rule (`call = word + "(" int + ")"`); it is a rule of its own that skips nothing (`call-glue`).  Open: `+` between rule names in the body of a hyperrule, and `+` with a group, an option or a repetition as an operand.
- [x] **`§26/38` — Pattern rule inside an island fails** (same root cause as `§26/27`).  Fixed 2026-12-12 (`tests/pattern/scope.hbnf`, four backends): the scope check took a literal join (`K + "S"`, `"un" + K`) in a pattern rule of an included file for a rule that is not defined; a name with a quote or a plus in it is a pattern, and is looked up when the rule is used.
- [ ] **`§26/39` (Ada) — Self-recursive list rule** (`x = *( "<![" x "]]>" | y )`) emits undefined `"Ignored_Type"`.  Reproduces (`X_Type` is used by `X_Entry` before it is declared); the fix changes the list element to an access type throughout the Ada emitter (parse, visit, map, free), which is retiring in Phase 3: not fixed, by `R252`.
- [x] **`§26/40` — Backend mismatch on lookahead inside `ws` repetition** (C refuses; Rust/Zig/Ada accept silently).  Fixed or never present in this form (2026-12-12: all four backends refuse a `ws` with a lookahead alike, with the same message).
- [x] **`§26/44` — Pattern instance with non-literal argument holding lookahead** warns "read a character at a time".  Done 2026-12-12 (`tests/scanlook/instance.hbnf`): the warning is true (an instance whose argument has alternatives that overlap, with a lookahead, cannot be scanned and is read a character at a time) but named the lookahead and gave advice that cannot be followed in a pattern; it now says the alternatives overlap, and for an instance that the argument holds them.  A rule whose lookahead alone is the cause keeps its text.
- [x] **`§26/45` — Guest `%i` island error mis-attributed** to the `sensitivity` line.  Does not reproduce (2026-12-12: an error in a guest file is reported at that file's line).
- [x] **`§26/53` — `!` and `&` refuse bare code points** (`!0x7B`): a single ASCII code point is the literal of length one, in all backends (`tests/lookahead/phrase.hbnf`); a range is named by a rule, and the message says so.
- [ ] **`§26/60` — Up-reference interaction gaps:** Up-ref + `%col`/`%num` refused; lookahead over rule using up-ref refused; root-bound guest leaks unprefixed root rule beside `^.name`; `--writer` omits up-ref `$K`.  Looked at 2026-12-12, one by one: up reference with `%col` and with `%num` parses correctly (the refusal is gone); "a root-bound guest leaks an unprefixed root rule beside `^.name`" does not reproduce (`tests/upscope/host.hbnf`: the root's `list_name_t` is the root's, the guest's types are `g__…`) and needs the example it came from; a lookahead over a rule that uses `$K^` is refused by design, with the workaround in the message (`!$K^` written itself); `--writer` with an up reference is refused because the writer has no frame numbers at all ("c follows", the W-grammar work).  Open: those two refusals as features.
- [x] **`§26/7` — Pattern instance naming:** Named after pattern (`marked-x42x42`) instead of calling rule (`strong`).  Done 2026-12-12 (the author: rename it; `tests/pattern/ok_fold.hbnf`, `Fold_Pattern_Instances` in `hbnf_grammar.adb`, all backends): an instance made with a literal or a pattern argument that is read nowhere else than as the whole of one rule becomes that rule.  Generated names change in `corpus/graphql`, `corpus/html` and two `tests/params` grammars (`arguments_const_t`, `script_t`, `chardata_t` are now the node types, not aliases of names made from arguments).
- [x] **`§26/10, 19, 20, 32` (Rust):** Rules named `body(X)` or `default` collide with `parse_body_*` / `Default::default()`; `as` captures trigger `unused_assignments` under `-D warnings`.  Do not reproduce (2026-12-12: rules named `default` and `body` generate, compile and run; a grammar with `as` captures compiles under `-D warnings`).
- [x] **`§26/12` (Ada):** Raw TAB (`0x09`) emitted inside Ada string literal when char rule has lookahead.  Does not reproduce (2026-12-12: a lookahead over a tab in a char rule, a phrase rule and a text rule; no raw TAB in the Ada output).
- [ ] **`§26/33` (Tree-sitter):** Drops lookaheads, over-matching comments and raw text.
- [ ] **The comparisons with OpenBSD's parsers are run by hand** (`tests/bytetest/`: `byteident.sh`, `ntpd-proof.sh`, `unwind-ident.sh`; they need an OpenBSD tree).  Nothing runs them, so both bind grammars stopped compiling unnoticed, and against a current tree the OpenBSD files do not build under the scripts' `-Werror` with the host gcc (`bounded` and `syslog` format attributes).
- [ ] **`R696` — User rule named `word` trap:** Quietly hijacks keyword matching; emit a lint warning or rename internal hook.
- [ ] **Zig `->>` tree rewrite limitation (`hbnf_zig.adb:4393`):** Refuses `->>` with contexts, frames, switches, or bit rules, and leaks template text.
- [ ] **Ada status-return API (`R396`):** Generated Ada still raises `Parse_Error` instead of returning a status value.
- [ ] **Stale error strings (`ARCHITECTURE-AUDIT` Part 4):** `hbnf_compilable.adb` (~lines 1393/1397/1461/1464) and `hbnf.adb` (~lines 365/375/519/549) still say `"only the C backend"`; `hbnf_grammar.adb:13220` omits `key` and `generate`.

### 3.3 Code, Documentation & Repository Hygiene

- [ ] Deduplicate `Class_Kind` (declared 5× instead of once in `hbnf_shape.ads`).
- [ ] Clean up `tests/consequence.sh` unused `MODE r` branch; verify `hbnf_compilable.ads:7-15` bounds comments.
- [ ] Refresh [`USENIXSUBMISSION-v2.md`](USENIXSUBMISSION-v2.md) against quiet benchmark figures (`USENIXSUBMISSION.md` stays the v1 snapshot).
- [ ] External / disk housekeeping: remove loose `hbnf-*.tar.gz` tarballs, core dumps, and 14 finished worktrees; archive loose `.txt` notes to an Attic (`R119`); bump Alpine `testing/hbnf/APKBUILD` pin (drop stale `mustache-ada` dep and `libhbnf-sources.patch`) and update `buildabook`.

### 3.4 Already Closed `§26` Items (Do Not Re-Work)

- **Fixed:** `1` (lookahead `'c'` half), `2`, `3`, `4`, `5`, `6`, `9`, `13`, `14`, `16`, `17`, `18`, `21` (UTF-8 half), `22`, `23`, `24`, `25`, `27`, `28`, `29`, `34` (XML context speed), `35`/`36`/`37`/`39` (tape contexts/blocks), `43`, `55`, `56`, `57`, `58`, `59`, `61`, `63`, `65`, `66`, `69`, `R674`→`R676`, `R677`.
- **Does not reproduce / By design:** `11`, `26`, `30`, `38` (by design), `67` (needs repro), `68` (prototype C bug).

### 3.5 Hardening Findings (2027-01-01 Evaluation, Fixed in Track A)

- [x] **Generated C does not compile under strict `-std=c17` on glibc 2.36:** the Linux chunk mapper uses `MAP_ANONYMOUS`, which strict ISO mode hides (`hbnf_c.adb:4691`).
- [x] **`corpus/yaml/yaml.hbnf` is exponential on nested flow collections:** the alternatives of `fitem` and `fmitem` each read the same key node again (`yaml.hbnf:37-44`); 46 bytes, 22 levels, about 1 s.
- [x] **A suite can pass with no cases:** `tests/writer.sh` prints `PASS` for `bgpd` in Rust with 0 of 4 files parsed.
- [x] **`tests/check.sh` does not run every suite:** `SUITES` misses `scope-facts`, `tailrec` and `layout-ir`.
- [x] **Rust test drivers hide warnings** with `-A warnings`.
- [x] **No push or nightly CI** beyond `lispfmt.yml`.
- [x] **`uN`/`iN` of other than 8, 16, 32, 64 bits** made invalid C (`uint7_t`): widened, with an exact N-bit range check, in all four backends.
- [x] **`bool`/`flag` read any word,** giving `false` for one it did not know: they now match `yes`, `no`, `on`, `off`, `true`, `false` only, in all four backends.
- [x] **The root of `corpus/yaml/yaml.hbnf` is picked wrong** without `--root=yaml`: a `root <rule>` directive, pinned in the grammar.
- [ ] **The emitted parser has mutable global state** (`hbnf_arena` and others, `hbnf_c.adb:4675`), so it is not re-entrant.
- [x] **`parse_text` does not carry `--prefix`:** `--prefix` is on every entry point.
- [x] **String views packed the pointer into 48 bits.**  `hbnf_str` is a `(const char *, size_t)` pair; the packed word only with `-DHBNF_PACKED_STR` (`tests/views.sh` runs both).  The tree is larger for it, on JSON (x86_64 gcc -O2): `value` 16 to 24 bytes, `member` 24 to 40, an array item 24 to 32; a 2 MB document peaks at 9.6 MB of memory instead of 7.4, and parses in the same time (CPU 5, median of 15: 3.66 ms against 3.63, on a loaded machine).  2027-01-02.
- [x] **Rules named `word`, `int` or `str` whose body is only literals made C that does not compile** (`scan_int` undeclared): such a rule is renamed `int-rule`, as one that builds a structure is (`tests/names/int.hbnf`, `str.hbnf`).  Fixed 2027-01-01.
- [x] **`corpus/js/js.hbnf` was exponential on nesting** (about 5× a level; valid destructuring 16 deep was refused by the step limit).  The left side of `update` is read once, and the C parser remembers the failures of the rules `--lint` flags as repeated recursive prefixes (`templates/c_memo.tmpl`, `tests/scaling.sh`).  Done 2027-01-01, C only.  Open: a rule that matches and is given up is still read again, and grammars with contexts, frames, rewrites or forks remember nothing.
- [x] **The step limit overflowed on 32-bit hosts** (`HBNF_MAX_STEPS + 1024 * len` wraps from 4 MiB of input): the budget is held at the largest `size_t` (`tests/std.sh`).  Fixed 2027-01-01.
- [x] **The chunk mapper knew only `MAP_ANONYMOUS`, on Linux:** `MAP_ANON` is used where that is what the headers show (BSD, macOS), and `malloc` where neither is.  Fixed 2027-01-01; not run on a BSD or macOS host.
- [ ] **The recursion guard does arithmetic on `__builtin_frame_address`,** which is undefined behaviour.
- [ ] **`parse_text` leaks the text a rewrite made:** a grammar with `=>` or `=>>` drops the buffer of the last rewrite at the next parse without freeing it.  `parse_ctx_text` and `parse_ctx_free` give them back; the old entry points cannot free them safely, since a caller may hand that text back to be read (found 2027-01-02, LeakSanitizer).
- [ ] **C overflows the stack on deep enough input** (JSON, 8 MiB stack, x86_64 gcc -O2: about 40,000 nested `[`, measured 2027-01-02).  The depth limit and the stack-pointer guard that refused such input are gone (`HBNF_MAX_DEPTH` is 0 unless set, `tests/scaling.sh`): a program that reads untrusted input sets it.  Left: the recursion that remains is mutual recursion, which the tail-loop rewrite does not touch.
- [ ] **Rust, Zig and Ada overflow the stack on deep valid input** (10,000 nested `[` in JSON).  Recorded 2027-01-01 (Grok); the repair is Track B step 1.

### 3.6 Found in use (2027-01-01, seatuya's parsers, ahead of a server)

- [ ] **Loading is not thread-safe.**  The `hbnf` that generated seatuya's parsers (`~/.local/bin/hbnf`, 2026-12-10) writes every piece of parser state as a plain global.  `main` makes the default context and frames per thread or per context, but `runtime/hbnf_tape.h` still has `tape`, `tape_n`, `tape_cap` and `tape_hard` as globals, and seatuya's `seatuya-device` and `tuya-device.yaml` are tape grammars: on `main` they are still not thread-safe.
- [ ] **The process exits when memory runs out while parsing** (the parse returns "out of memory" since 2027-01-02 for every allocation the context holds, in grammars without rewrites or `statements`: `tests/api.sh` fails each in turn.  Left: the rewrite, macro and statement engines, whose temporaries must be listed in the context to be reclaimed; the temporary name lists of the context sets; and the C of a grammar's own that calls `hbnf_oom` or `hbnf_new`, as `corpus/c/cpp.hbnf` does): `hbnf_oom` (`hbnf_c.adb`) and `die` (`runtime/hbnf_skalibs.c`) call `exit(1)`; `runtime/hbnf_tape.h` and `runtime/hbnf_scalar.h` call `abort()`.  A server cannot refuse one file and go on.
- [ ] **Two generated parsers both export `parse_text`** whatever prefix is asked for.  Fixed on `main` (`--prefix` and `prefix "x"` rename the entry points); the 2026-12-10 build ignores both, and seatuya renames with `-Dparse_text=` where it compiles.  Its grammars also say `prefix none`.  Nothing showed that the installed tool was old.

Plan, in order:

1. **Names** (no engine change).  `tests/std.sh`: link two parsers made with `prefix "x"` in the grammar, and one with `prefix none` overridden by `--prefix`.  `hbnf --version` names the revision and the generated file's first line carries it.  `make install` for hbnf (there is none: no `configure`, no `Makefile`), then replace the old copy.  seatuya: give each grammar a prefix, regenerate, drop the `-Dparse_text=` renames.
2. **Threads** (with A6).  Context sets, then the tape (ahead of macros and rewrites, since a user needs it), then the rest; `hbnf_def` loses `__thread` and `NAME_ctx_new` / `NAME_parse` arrive.  Test: two threads, each with its context, parsing with a tape grammar and a context grammar under ThreadSanitizer; `nm` shows no writable engine symbol.
3. **Memory** (after the caller-owned context, which gives the failure somewhere to go).  Every allocation failure makes the parse return false with "out of memory": `longjmp` to a `jmp_buf` in the context from `hbnf_oom`, `die` and the two `abort()` sites, with allocations outside the arena listed in the context so they are reclaimed.  Test: an allocator that fails at the Nth call, for every N, under the address and leak sanitizers; the parse after it succeeds.

### 3.7 Large literal maps (the author, 2027-01-01)

A fixed map is written today with no new syntax, one pair to a line, as a choice of literals with a `->` each
(`entity = "&gt;" -> ">" | "&lt;" -> "<" | "&" -> "&"`), and the rewritten text is what the rule above holds
(`doc = *piece as ALL -> ALL`).  The lookup behind it does not scale:

- [ ] **A choice of literals is tried one entry after another** (C: `expect_lit`, then a mark reset on a miss), so a
  map of n entries costs up to n tries at each place.
- [ ] **A large one is far too costly to build:** the HTML5 entities (2,123 entries with a `;`) take hbnf 272 s and
  41 MB, give 36,224 lines of C (1.6 MB), and `cc -O2` takes 50 s and 1 GB on them.  The output is right.  Find what
  grows faster than the list, before or with the lookup.

Plan:

1. **Measure first:** generation time, C size, compile time and parse speed (`taskset -c 5`) for maps of 10, 100,
   1,000 and 2,123 entries; fix the generator's growth.
2. **A byte trie as nested `switch`** for a choice whose alternatives are all literals (each with or without a `->`).
   It needs no end marker, so it serves literals in running text, and takes no new syntax.  The parser means what it
   meant: where the order of the choice picks a shorter literal before a longer one, it still does.  The wanted-text
   list of an error message stays, cut short for a long one.
3. **A perfect hash, measured against the trie:** for a large fixed table of keys with a known end (here the `;`), a
   hash with no collisions, chosen when the parser is generated (djb's `cdb` is the model for a constant table, though
   it probes).  Keep it only where it beats the trie on size or speed.
4. **Keys added while parsing** (XML's declared entities) stay in the context's red-black tree.

Test: the same accepted text, output and refusals as the tried-in-order code for generated maps with shared prefixes
and literals that are prefixes of each other.  C first; the Rust emitter that replaces `hbnf_rust.adb` takes it from
the same place, and the retiring emitters get nothing.

---

## 4. Master Engine Implementation Roadmap (Strict Dependency Order)

> **CRITICAL ARCHITECTURAL GATE (Phase 4 vs. Backend Parity):**
> Do **NOT** port remaining C-only features (GLR, `--forks`, `tape`, `tailq`/`rb`, `hidden`/`hiding`, template functions, `choose ... with replacement`, `macros`, `statements`, Ada status-return) into the 4 hand-written Ada emitters (`hbnf_{c,rust,zig,ada}.adb`) if Phase 4 (`R708`–`R724`) is coming next — that code would be thrown away once `languages/` rewrite grammars replace those 32,000 lines of Ada.
>
> **Chosen (the author, 2026-12-20): Path 1, the real pipeline first** (Option B): Phase 0, then a language-neutral Tier-1 Parser IR lowered from one tree by C and Rust together, then `layouts/` and `languages/`, then COBOL and C++23 once on that pipeline.  An IR op is accepted only if it is in the tree `--backend=ir` prints and two backends lower it: no C text, signatures, labels or `#define` in the IR.

### Current Order (2027-01-01)

One step at a time: each built, tested on silentpc, committed and pushed before the next.  The phases below hold the detail; this list holds the order.

**Track A, hardening, ending in a tagged release.**  No new surface notation before the tag, but for `root`.

1. [x] **A1** `MAP_ANONYMOUS`: map only where the header shows the flag, else `malloc`; no feature-test `#define` in generated code; strict C17 in `tests/warnings.sh`; regenerate `filsys`'s parsers.
2. [x] **A2** YAML: left-factor `fitem`/`fmitem`; `tests/scaling.sh` (time at depth n, 2n, 4n).
3. [x] **A3** Tests and CI: no zero-case pass; `check.sh` fails on an unlisted suite; no `-A warnings`; push smoke CI (glibc, musl static PIE, sanitizers) and nightly full run.
4. [x] **A4** `uN`/`iN` 1 to 64 in the next wider type with an exact range check; strict `bool`/`flag`; a `root <rule>` directive; the `"x<"` word boundary (3.2); tail calls and iteration where possible: done 2027-01-01.  Direct right recursion with any number of bases and tails is a loop; mutual recursion, and tails that begin alike, still recurse.  Rule names `node`, `word`, `int`, `str` (3.1, 3.5).
5. [x] **A5** `--lint` warning for a repeated recursive prefix; step and rewrite budgets with an override; scaling tests over every corpus grammar; failures of the flagged rules remembered, so `corpus/js/js.hbnf` is no longer exponential; a step budget that does not wrap on 32-bit; `MAP_ANON`.  Done 2027-01-01 (C).
6. [ ] **A6** C only.  A pure explicit context: every engine static in an optional part of `hbnf_ctx`, emitted only when the grammar uses the feature, no `__thread` (old entry points stay as wrappers); `NAME_ctx_new`, `NAME_parse`, `NAME_error` (caret), `NAME_ctx_free` and `--header`; `(const char *, size_t)` views, the 48-bit packing `-DHBNF_PACKED_STR` only; `HBNF_MAX_DEPTH` 0 (no limit) by default, a portable counter under `-DHBNF_MAX_DEPTH=N`; a grammar that says `language X` is refused under `--backend=Y`; strict C17 with no GNU extension that is not needed.  `--prefix` is done.  Native code (template functions and the helpers it calls) is given the context as an argument, `hbnf_ctx *` (the author, 2027-01-01): the grammars that call the engine are edited.  Moved into the context: frames, white space rules, switches, forks, contexts, rewrites, macros, statements, tape, writer (`write_<root>` takes the context), `--idref` decoding (`config_decode` takes it), the code-page report; `hbnf_def` is the one writable engine symbol left.  Done since: the context API (`parse_ctx_new`, `parse_ctx_text`, `parse_ctx_error`, `parse_ctx_free`; the names the author chose 2027-01-02, `parse_ctx_text` because `parse_ctx ()` is taken) and `--header=FILE`.  `hbnf_def` is a plain `static`: `parse_text` and the other old entry points are for one thread at a time (a change: they were per thread), and threads use `parse_ctx_text`.
7. [ ] **A6b** Language hygiene (moved from Track B, the author, 2027-01-02): a warning, then proceed, on a rule defined twice in one file (overrides across `%include` and for islands stay silent); wire division by zero fails the parse; RFC 5234 core rules preloaded and rule names case-insensitive in ABNF mode; clearer `--lint` text for token or phrase inference.
8. [ ] **A7** Claims: measure the YAML figures again after A2; the `%scan` cross-check harness, or keep the wording that there is none.
9. [ ] **A8** A doc-link check; Core Semantics in `REFERENCE.md` (`|`, `/`, greediness, context rollback, rewrite order); root documents down to `README`, `REFERENCE` (with `WIRE` folded in), `ROADMAP`, `TUTORIAL`, `CLAUDE` and the essays; the output exception in `LICENSE` and the grammar's SPDX line in generated headers; full check; tag `v0.9.0`.

**Track B, architecture, after the tag.**

1. [ ] Stack safety in Rust, Zig and Ada (§3.5): no valid input overflows the OS stack; iterative or explicit-stack lowering built once, through the IR and `languages/`, not in the retiring emitters (the author, 2027-01-02: before the tag, C only).  Then the reports on tree ergonomics (field labels, flat lists, wrapper collapsing, left-recursive associativity: pros, cons, line counts, generated API) and on token or phrase classification, before 3.9 is specified; no syntax from either without approval.
2. [ ] Finish the IR carry; shrink `rs_callfn`, `rs_scan_sel` and `rs_c*` in `languages/rust/ir.hbnf` where total C plus grammar drops.  `scripts/ident.sh` stays strict.
3. [ ] Specify the minimal 3.9 before building it: `input ir` / `input tree`; `op.(...)` and `op.x`; one wildcard, `_` (`*_` for any number of siblings, backtracking across them); `$X` structural equality; `->` and bottom-up `=>>`; automatic skip of subtrees that cannot match, and `skipping` only if needed; origin tracking (span and trivia carried through rewrites).  Parked until a real grammar needs them: `solve`, `@cost` covering, the five traversal strategies, scoped dynamic rules.  Spellings are approved before they are built.
4. [ ] Build 3.9, C first, and move `languages/rust/` onto it.
5. [ ] Delete `hbnf_rust.adb`; only then relax `ident.sh` for Rust (real `enum`s, borrowed `&str`).
6. [ ] One cursor-continuation lowering of `=>` for all backends through the IR.
7. [ ] Zig, Ada, then new `languages/<lang>/`.
8. [ ] Then, each with its syntax confirmed first: 3.8; wire Choice 1 with bounded seek and slice and sub-stream `decode`/`encode`; context primitives; selective packrat (only rules flagged for repeated recursive prefixes, constant space); spellings without `%` (§5 C 12); Core C4's small library; the OpenBSD daemons ([`corpus/PLAN.md`](corpus/PLAN.md)).

**Backend tiers.**  Tier 1: C, Rust, Zig, Ada, then Python, TypeScript, WebAssembly.  Tier 2: D, Free Pascal, Odin, as `languages/` directories with no new Ada emitters.  Tier 3: the rest.

**Decisions for later phases** (precedents in brackets).  Wire: bounded, non-escaping sub-stream seek and slice (DaeDaLus), offset assertions kept apart from overlapping fields, `decode`/`encode` on a framed slice (Nail), DaeDaLus cited as related work.  `$X` over trees is structural equality, not unification (Prolog).  Memoization: only rules statically flagged for repeated recursive prefixes, keyed by position and context epoch, in constant space; automatic left-factoring where safe; `--lint` reports certified-linear, memoized or unbounded.

### Phase 0 — Triage, Hard Blockers & Name Mangling

1. [x] Fix `hbnf.adb:283` (`--layouts=DIR`), cherry-pick `parse-no-copy` (`8c7d594`), and `-v`/`--version` (the named commit `0f869a2` does not exist in the repository; the flag was written fresh).
2. [x] Fix `§26/52` (Zig exponential nesting: **done 2026-12-12**, see its entry in §3.1; the Zig compiler it was waiting for is installed), `§26/34 & 51` (`%i` keyword word-boundaries: **done 2026-12-12**, option c, see its entry in §3.1).  (`§26/50` and `§26/21` are done, see IMPLEMENTED.md.)
3. [x] `-std=gnu99` and `g++ -std=gnu++11` compile gates (`tests/std.sh`, 23 grammars and option sets; `R146`, `R147`) pass; the generated C is C99 with the GNU extensions it uses (`({ })`, `__typeof__`, `__thread`) and builds as C++.  Q18, Q19 and Q20 are still the author's (§5 A); Q21 is settled by what is built: C99 (GNU), not C11.
4. [x] Name-mangling rules (`R678`–`R684`), built in `42a5d57` (`tests/lexer.sh`) and checked again on 2026-12-11 in the four backends (`a-b` and `a_b` become `hyper_a_b_1` and `hyper_a_b_2`, `int` is `hyper_int`, `quoted-key` is `quoted_key`): `hyper_` default prefix for HyperBNF dialect (preserving `bnf_`/`ebnf_`/`abnf_`/`ybnf_`), dialect-prefix on output-language reserved-word fields, `-` → `_` without counter, global counter `_1`, `_2`, ... only for non-identifier chars and case-folded collisions.
5. [x] §3.3 code hygiene: two stale "only the C backend" strings, 4 dead templates deleted, `Class_Kind` declared once in `hbnf_shape.ads`, the local path in `tests/lexer/look-ws.hbnf`, the unused `MODE r` branch.  (The audit's other string items no longer exist in the tree; the bounds comment of `hbnf_compilable.ads` is not verified.)
6. [x] Honest test gates (2026-12-20): `cpp` has no fallback for a difference from gcc and needs the gcc its tables are of; a missing compiler is `SKIP` and `check.sh` records `skip`; `treesitter` fails on a refused program that parses; the HTML oracle excuses only the grammar's documented limits; `emit` checks what it used to discard; an expected refusal is no longer printed as `FAIL` on a `PASS` line (`abnf` had been failing behind those lines since `562186a`).
7. [x] Numbers in range in Rust, Zig and Ada, as C since `21449df` (`tests/numbers.sh`, four backends).
8. [x] No bare `-w` in `tests/`.

### Phase 1 — Islands, Switches, Scanner Fixes & Core Notation

1. [ ] **Island own-`ws` (built), bounded islands `guest.rule in $R` (built in C 2026-12-11, `tests/inside.sh`; Rust, Zig and Ada refuse it), own-`charset` (whole-input `charset` first; an island of another code page than its host waits on a host way to read bytes that are not UTF-8):** Per-guest whitespace scanner, per-island character encoding (`charset`), and bounded slice parsing with host position mapping, so a guest island (`include "guest.hbnf" as x`) can decode in one code page (e.g., `Shift_JIS`, `EBCDIC`, `Windows-1252`) while the host grammar uses another (`UTF-8`, raw ASCII).
   - **Code pages (the author, 2026-12-11).**  Per-rule code pages and switching are DEFERRED (the author, 2026-12-11: see how far the file-level `charset` goes first; take up the rest only if it proves useful); what follows is the design kept for then.  Built: whole-input `charset "NAME"` in the file the parse starts from, a byte order mark (UTF-8, UTF-16, UTF-32) when there is none, UTF-8 when there is neither; anything but plain UTF-8 is said once on stderr, as a diagnostic and not an error (`tests/charset.sh`, C only).  No `charset` means raw octets read as UTF-8.  Decided, not built: the code page is a property of a rule, written in its header, `foo charset(SHIFT_JIS) = ...` (spelling a); `charset(raw)` is the raw octets; the bit-field layer works with the code page in force and never resets it to raw.  Two effects of it: (1) the rule is read in that code page, and is the rule to use when the code page in force is that one (a specifier: `foo charset(SHIFT_JIS) = ...` applies only when the code page is SHIFT_JIS, so one name can have a clause for each code page); (2) when the rule matches, the code page is that one for what follows, undone on backtrack (as `=> grammar(x)` is).  Positions stay byte offsets (the matcher decodes on read, in C first; a grammar pays only if it uses it).  Both kinds of switch are needed, as an island's are (the author, 2026-12-11: "jmp vs jsr"): a call that changes the code page for the length of a rule and puts it back on return (jsr: the rule's header, an island), and a switch that stays (jmp: `=> charset(x)`, as `=> grammar(x)` stays), each undone on backtrack.  Open: spelling (c), on the call site (`utf8-part in charset(UTF-8)`); whether (2) is on by default or written (`=> charset(x)`, Phase 1 item 2).  An included guest file's own `charset` waits for this (today it is refused).
2. [ ] **Switch Phase 2 & Phase 3 (`CONTEXTS` §22, `§26/31`):** (Token rule overrides are BUILT in C, Rust, Zig and Ada, 2026-12-11: a switch target's rule of characters replaces the host's of the same name while it is in force, in every way a phrase rule reaches a token rule; a token rule built from a replaced one is refused.  The explicit return `=> grammar(^)` is BUILT in all four backends.  A guest rule named like a built-in type the host reads (`int`, `word`, `str`) was ignored without a word; it is refused now, with the reason.  Phrase-rule variants are BUILT in all four backends (2026-12-12): a phrase rule that a switch target replaces becomes a choice of the host's body and each replacing rule, by a guard on the grammar in force (`B_Grammar_Is`, made by the reader, no new syntax); `tests/switch/phrase.hbnf`; the SGML delimiter experiment (`stago`) works.  Left: scalar overrides proper (a built-in type replaced by the guest's rule), and the `tape` layout with variants (a rule with a capture, `as`, is not generated for `tape` at all yet).)  Token/scalar overrides, explicit return to host grammar, backtrack-safe code-page switching (`=> charset(name)` / `=> charset(tag)` alongside `=> grammar(x)`, restoring the outer code page on speculative backtrack, `%scope` exit, or host return), and phrase variants in `ast`/`tape`.
   - **The dross (the author, 2026-12-12).**  Rules stay clean by weeding out blanks, `;` and `,`, block markers and delimiters, yet the grammar must be able to remember and examine them ("how did we get here", for example which of `,` and `;` was used as the sequence operator).  Three steps, in this order: (1) BUILT in C, Rust, Zig and Ada (2026-12-12, `tests/blanks.sh`): the blanks as an element, `ws as K` and `$K`; (2) a value test on a capture (choose by what it held), spelling to be shown to the author first; (3) a capture kept on the node for tools.  Not closed by (1): `§26/46` and `§26/47`, a lookahead is still tested after the implicit skip.
   - **Suites red, now green (2026-12-12).**  `emit` failed for every Ada `%action` since `487063b` (the generated `Parse_Text` no longer has the local `T`; the hook now reads `P.Text`); `wire` failed on one stale Zig driver since `42a5d57` (`tests/wire/net_main.zig` named `Bnf…` types, now `Hyper…`); `abnf` was never red (its last line is a check that expects FAIL).  `wire`, `abnf` and `emit` belong in the list of suites run before a push.
   - **Open (found 2026-12-12 while doing `§26/49`):** a scanned rule that can match nothing and starts with a lookahead accepts the empty match without the lookahead.  `tests/scanlook/dirs.hbnf` (`dirs = &"%" *( tagd | otherd ) [ ... ]`) is kept from being scanned only by the first-byte check in `Choices_Ok`; with that check relaxed for every rule (alternatives `"%T"` and `"%O"` part at the second byte), `#1---` is accepted although a directive is needed.  So the relaxation (`Parting`, leading literals that part) is on for the whitespace rule and what it reaches only; for any other rule it needs this fixed first.
3. [ ] **Scanner & Factoring Fixes (`§26/46`–`49`, `§26/35`–`40`, `§26/44`–`45`, `§26/53`, `§26/60`).**
4. [ ] **Multi-line start..end error spans (`R381`)** and **rewrite hygiene** (fresh/gensym names).  Spans done 2026-12-12 (the author: the start of the unfinished construct): the second place of a message names the span, `1:1:0..13:1:162: the block that begins here is not finished:` (and `inside the block that begins here:` for an error three or more lines into one), in C, Rust, Zig and Ada; the first line is as it was.  The generated lispfmt parsers and hbnf's own template reader were made again.  Hygiene: not yet (the author, 2026-12-12: no clash found to fix).
5. [ ] **Core notation & wire completions:**
   - [x] `unique` / `distinct` synonyms (`R642`, `R650`) and `( a b c ) intersect ( b )` semantics (`R651`): closed as superseded (the author, 2026-12-12): `all of`, `some of`, `any of`, `choose k`, `permute k` are the "each at most once" operators and `a intersect b` is built; `unique`/`distinct` are added if the author names what they mean.
   - [x] Value refinements `where (v <= 65535)` over typed scalars (`CHARLAYER` I2): built 2026-12-12 in C, Rust, Zig and Ada (`tests/value.sh`): `v` is the number the element before matched (sign and digits), `col` its column; both in one condition.
   - `charset` directive & full code-page decoding beyond raw bytes and UTF-8 (`R28`, `R351`): single-byte code pages (`ISO-8859-*`, `Windows-125x`, `CP437`/`CP850`, `EBCDIC CP037`/`CP1140`), multi-byte/stateful Asian & legacy code pages (`Shift_JIS`/`CP932`, `EUC-JP`, `GBK`/`GB18030`, `Big5` — proper lead/trail byte decoding so literals, escapes, and character ranges never misfire on trail bytes such as Shift_JIS `0x5C` `\` or `0x22` `"`), `UTF-16`/`UTF-32` (with surrogate pairs), optional `iconv`, and round-trip writing. Integrates directly with islands and switching: file/island-level `charset <encoding>` plus dynamic `=> charset(x)` for embedded islands (MIME parts, XML/HTML encoding declarations, EBCDIC-in-ASCII frames) with zero overhead when unused.
   - String slice `@Off:Len` and unit suffixes (`b`/`B`/`c`/`W`, `R350`, pending Q19).
   - [x] Enum-typed bit fields (`sub:4 of sub-LDU-B28-1`, `§26/70`): built 2026-12-12 in C, Rust, Zig and Ada (the author approved the meaning: `name:bits of rule`, the rule a text enum, the field typed by it, values outside it refused; `tests/wire/enumf.hbnf`, `WIRE.md`).
   - `--idref` per-type `*_find()` and `merge_*` helpers (pending §5 Q15).

### Phase 2 — Advanced Parsing Facilities (Unblocks C++23 & ALGOL 68)

1. [ ] **GLR / Generalized Ambiguity Resolution (`R343`, pay-only-for-what-is-used)** with SPPF merging or selective memoization on ambiguous nonterminals.  **Measured first (the author, 2026-12-12), nothing built:** `corpus/cpp/slice/ambig.hbnf` and `tests/cpp-ambig.sh` read the ambiguous C++ statements with named scopes: 27 of 28 as the standard demands, in milliseconds, plain and with `--forks`; the one gap is the delayed class body (a bounded island, built).  The engine limit it found, that `--forks` made no retry where a block (`%bind`, `as`, `in`, `%scope`) follows in the sequence, is **closed** (the author, 2026-12-12: fork resume): a fork now resumes through the blocks a mark can take back (`Fork_Safe_Block`, `hbnf_c.adb`; `tests/forks/blocks.hbnf`), and a scope made by an abandoned guess is logged and taken away with it.  Findings in `corpus/cpp/PLAN.md` item 4.  Recommendation to the author: GLR deferred until a grammar shows an input lookup and ordering cannot settle.
2. [x] **Indirect left recursion (`R168`).**  Built 2026-12-12 (the author: inline and say so; `tests/leftrec.sh`, `tests/leftrec/indirect.hbnf`, all four backends since it is done in the reader): `Inline_Left_Recursion` in `hbnf_grammar.adb` writes the rules on the left path into the rule where it begins, until the recursion is direct, and the existing loop reads it; the tree has no node for them, and a warning says so.  A cycle behind something that can match nothing, through a rule with an action or a guard, or longer than 8 steps stays refused.
3. [ ] **Scoped symbol-table & namespace facts** (named scopes `%scope(N)`, `within N`, `%import N` built 2026-12-12 in C, `tests/scopes.sh`: Rust, Zig and Ada refuse them until the Phase 3 pipeline; typed entity categories are separate `context`s, as the test shows; `using` of one name and `inline` namespaces are not built): Extend flat LIFO `context`/`facts` to named scopes, scope re-entry (`A::B::f()`), inheritance/import (`using namespace`), and typed entity categories (type, template, concept, namespace, mode, operator priority, value).
   - [x] **Scope exit enumeration (`%exit`, all 4 backends, `tests/scope-facts.sh`):** `%exit(ctx as N [where N.attr <op> K]) { ... } | %action { ... } | %where { ... } | %where (N.attr <op> K)` iterates unique active names added to `ctx` since the innermost `%scope` opened, firing only on committed `%scope` exit (never on failed speculative branches). Committed `%scope` closes use `scope_end(mark)` to unwind local bindings while preserving `fact_put` and `fact_inc` updates on enclosing outer-scope names (`3d25aa0`, with shadowing isolation and full outer-branch backtrack safety).
   - [x] **Counting facts (all 4 backends, `tests/scope-facts.sh`):** `=> tag.attr += K` / `=> tag.attr -= K`, declarative predicates `%where (tag.attr <op> K)`, and target accessors (`HBNF_COUNT`/`HBNF_INC` in C, `cx_fact_count`/`cx_fact_inc` in Rust/Zig, `Cx_Fact_Count`/`Cx_Fact_Inc` in Ada), recorded on the same undo trail as `fact_put` and `ctx_add` with zero overhead when unused (`#ifdef HBNF_FACTS` in C).
4. [x] **Annex A surface notation (`R594`):** `opt`, `X-seq`, `X-list`.  Built 2026-12-12 (the author: inline elements; `tests/annex.sh`, all four backends; reader only, `Expand_Annex_Sugar` in `hbnf_grammar.adb`): an undefined `X-seq`, `X-list` or `X-opt` is `1*X`, `X *( "," X )` or `[ X ]` where it stands.

### Phase 3 — 3-Stage + Builder Rewrite Pipeline (`R708`–`R724`) & Post-Stage-3 Core C4 Insertion

1. [ ] **3.1 Freeze Tier-1 Parser IR (`irops.hbnf`, flexible op set — ~40 ops initial draft, varied as needed):** Refactor `hbnf_c.adb` into IR generation + lowering. *Gate:* Byte-identical generated C across all `corpus/` and `tests/` grammars.
   - **Step 1 kept (`a599634`, 2026-12-15):** `hbnf_ir.adb` (tree, printer, `Dump` of the rules as read), `--backend=ir`, `grammars/irops.hbnf` and its committed reader `ir/hbnf-ir.c` (`scripts/gen-ir.sh`), `man/hbnf-ir.5`, `tests/ir.sh` (371 grammars dump IR the reader accepts).  **Steps 2-10 reverted (2026-12-20, preserving `21449df`):** the 157-op C-string wrapper `hbnf_ir-c.ad[bs]` was removed (`stmt`, `fn-open`, `alt-goto`, SSE2 intrinsics, inline `Lower(Make(...))` never built an IR tree).  **Path 1 active (2026-12-20):** extend `HBNF_IR.Dump` into a genuine ~35-45 op language-neutral IR tree lowered by C and Rust together via `layouts/` and `languages/` rewrite grammars.
   - **How it moves (2026-12-21):** one rule kind at a time.  The node is built in `hbnf_ir.adb`, printed by `--backend=ir`, and lowered by C and by Rust; `scripts/ident.sh OLD NEW` must report no difference in any grammar's C or Rust.
     - [x] a choice of literals (`literals`).
     - [x] a use of one other name (`alias`).
     - [x] scanner rules (`token`, `native`); the scanner's own body is still written by each backend from the parser's elements.
     - [x] a plain run of literals and references (`seq`).
     - [x] an ordered choice of plain runs (`choose`, without shared beginnings or guards), with `starts`/`then` as hints.
     - [x] branches that begin alike (`shared` inside `choose`).
     - [x] a repeated item (`list`), a value or a group of plain runs.
     - [x] left recursion (`left-loop` in a `list`).
     - [x] unions: a choice of single names is a `choose` of one-step branches; a backend reads it as a value or as fields.
     - [x] context operations, first families: `bol`, `eol`, `ahead`, `not`, `as`, `same`.
     - [x] contexts: `in-ctx`, `not-in-ctx`, `add`, `remove`, `bind`, `scope` (not yet in the neutral IR: `within`, `hidden`, `%scope(N)`, facts, `%exit`).
     - [ ] valued rules (`name :: Type = ...`, `%emit`): **no longer held back for Core C4** (the author, 2026-12-23: "we won't wait for C4; for now, everything we planned for C4, we will use C for"): done with C as the jet language.  The type is written in the target's own syntax (`uint64_t`) and `%emit` is the author's raw C or Rust, both of which the charter keeps out of the IR; the pieces that are neither (`%scope(N)`, facts, `%exit`, `within`, `hidden`) wait for the same reason or because only C has them.
     - Ladders, forks and the quiet pass are not in the IR on purpose (C-only, derivable), so this list is complete for what C and Rust share without raw code.
   - **Nodes for sequences and choices (approved by the author 2026-12-21; `seq` is built, the rest follows in the order below).**  For `item = "new" name ";" | "new" num ";"`:

     ```
     (rule item skip ws
       (choose
         (shared
           (seq (skip) (lit "new" word))
           (branch 1 (seq (skip) (call name into name) (skip) (lit ";" bytes)))
           (branch 2 (seq (skip) (call num into num) (skip) (lit ";" bytes))))))
     ```

     - `seq` holds steps in order: `skip` (white space, written where it happens), `lit` with its match kind, `call NAME [into FIELD]` (no `into`: matched and not kept), `scan TYPE into FIELD` (a core type), `range`, `not-in`, `(repeat MIN MAX x [into LIST])`, `(ahead x)` and `(not x)`.
     - `choose` is ordered choice: branches are tried as written, and a failed branch puts back the position, the contexts it bound and what its `into`s set.  Memory reclaim is not in the tree: C derives it from the `into`s, Rust needs none.
     - `(shared (seq ...) (branch ...)...)` is a common beginning read once.  A lowerer that wants the branches flat (C, when it dispatches) puts the shared steps back in front of each, exactly.
     - `(branch N ... [starts BYTES] [then BYTES] [follows GUARD])`: `N` is the alternative as written (the value's tag).  `starts` and `then` are the bytes that can come first and second, **hints**: a backend that ignores them is still correct.  `follows` is the check `/` makes and is not a hint.
     - A list is `(list MIN MAX body)`; left recursion is `(left-loop (choose base...) (choose tail...))`.
     - Left out of the tree, because only C does them and they can be derived from it: operator ladders, forks, the quiet first pass.
     - **Build order**, each step byte-identical: sequences without choice or context operations; `choose` without `shared`; `shared`; lists; context operations one family at a time; valued rules.
     - **Decided (the author, 2026-12-21):** (1) a node may carry a hint only one backend uses, if ignoring it is still correct.  (2) Each backend has its own optimiser and shapes what it lowers in its language's idiom (`int | i64`: a tagged union in C, one integer in Rust).  What the backends must share is what is accepted, which branch wins and what is captured.  So a union node carries the branches and no result type.
2. [ ] **3.2 Migrate `layouts/` to rewrite grammars (`R709`):** Express `ast`, `tape` (including `str`/`bool`/`flag`/fixed-width numbers), `tailq`, `rb`, and custom opcode/SVG/table layouts (integrating `%role`/`%title` without Mustache) directly as rewrite grammars over Tier-1 Parser IR.
   - **What is there (read 2026-12-21):** `ast` (the default) has no code of its own; its decisions on structs, fields, enums, lists, scalars and unions are made in `hbnf_c.adb`, `hbnf_rust.adb`, `hbnf_zig.adb`, `hbnf_ada.adb`, `hbnf_shape.adb` and the `*_struct`/`*_enum`/`*_list`/`*_scalar` templates.  `tape` is `Tape_Layout` in `hbnf_grammar.adb` (rules rewritten to valued rules whose `%emit` calls C `tape_*`, C only).  `tailq` and `rb` are a C prologue and a `layout_ops` table of C macros (C only, 12 daemon grammars).
   - **Order (the author, 2026-12-21: "that order, engine last"):** (1) data-shape nodes in the IR, one kind at a time (`enum`, `scalar`, `alias`, `struct`, `list`, `union`), each derived from the rules, dumped by `--backend=ir`, tested, in the man page, and written by C, Rust, Zig and Ada from the tree, byte-identical (`scripts/ident.sh`); (2) `ast` as an explicit pass from IR to IR with types, first the identity, then compact, overlaid, spans and parents as choices in that pass; (3) the rewrite engine (an hbnf grammar over IR text, compiled to `.o`, linked into `hbnf`) last; (4) `tape`, `tailq` and `rb` use C as the jet language now (Core C4 does not gate anything, 2026-12-23; Core C4 can replace C later).
   - [x] `enum`  - [x] `scalar` (`text`, `ref`)  - [x] `alias` (it is `ref`)  - [x] `struct`  - [x] `list`  - [x] `union`  - [ ] `ast` pass: [x] `partial` on a field held by only some alternatives (C, Rust and Zig read it for compact nodes; the cycle analysis stays with each backend, as the by-value graph depends on how a backend holds a union), [x] the alternatives of a choice (`(alt (field ...))` in a struct, union or list item; C's overlay reads them, and keeps its slot algorithm and size thresholds as its own optimiser)  - [x] rewrite engine (E0-E3 below: the program tree built once, the layout parsers made from grammars and run, `--no-compact` and `--no-overlay` as rewrites, the options of the person as a node)  - [ ] the `ast` pass is done when `tape`, `tailq` and `rb` are layouts too: they hold raw C, and the author ruled (2026-12-23: "we won't wait for C4; for now, everything we planned for C4, we will use C for") that Core C4 gates nothing: raw code (`%action`, `%emit`, `%where`, `%bind`, valued rules) and these layouts are done now with C as the jet language
   - **Design of the rewrite engine (2026-12-22; approved 2026-12-22; built E0-E3, 2026-12-23).**
     - **What it is, using what exists.**  The reread rewrite `a = b c => "x" B "y"` already replaces the text a pattern matched with a template and goes on reading the new text (`corpus/c/cpp.hbnf` and `corpus/cobol/cobol-copy.hbnf` are text-to-text passes of this kind; C continues in the live parse, so there is no restart).  The IR is text (`hbnf-ir(5)`), and its reader is a parser generated from `grammars/irops.hbnf`, committed as `ir/hbnf-ir.c` and compiled by `hbnf.gpr` (`Languages use ("Ada", "C")`).  So a layout is a grammar `layouts/NAME/layout.hbnf` that reads the IR text with `=>` rewrites, made into C the same way, committed (`layouts/NAME/layout.c`, `scripts/gen-layouts.sh`, `make regen-parsers`), linked in, and called as `int hbnf_layout_NAME (const char *ir, size_t n, char **out, size_t *m)`.  No new syntax: `=>`, `=>>`, `->` (now spelled `->>`) and `as` are as `REFERENCE.md` has them (rule 3 of this file).  Nothing is interpreted at run time and no `dlopen` is needed (open question 11 stays open for `languages/`).
     - **The two ends.**  Out of Ada: `HBNF_IR.Print` (there).  Back into Ada: the generated reader builds a flat table of nodes (op, atoms, children) and a small Ada binding rebuilds `Node_Access` from it (no hand-written S-expression parser).  The text is the interface, so `hbnf G --backend=ir` shows exactly what a layout gets and gives.
     - **Prerequisite (E0).**  The backends read the types through per-rule builders (`Struct_Type (Rules, Idx)`), so a pass over a whole tree would change nothing they see.  E0: `Emit` builds the program tree once (`HBNF_IR.Program (Rules)`), the layout pass transforms it, and `Struct_Type`, `List_Type` and the others become lookups in the result.  Byte-identical, gate `scripts/ident.sh`.  This is the change I left out of the `ast` plan (the cache); it is needed now, because the pass must be seen by the backends.
     - **Steps.**  E0 as above (done 2026-12-23: `HBNF_IR.Use_Program (Rules)`, called in `hbnf.adb` before the backends run, builds the type of every rule once; the type builders look them up and `--backend=ir` prints the same nodes; a rule that is not the one built for is made afresh).  E1 (done 2026-12-23): `layouts/ast/ir.hbnf` (the grammar of the IR text, `include "../../grammars/irops.hbnf"`, no rewrite) and its generated parser `layouts/ast/ir.c` (committed, `scripts/gen-layouts.sh`), `cli/hbnf-layout.c` (reads the text through the layout and hands the tree to Ada, one call for each node and atom) and `hbnf_layout.ad[bs]` (`HBNF_Layout.Apply`), called in `hbnf.adb`: the type tree goes through the `ast` layout before the backends read it; `tests/layout-ir.sh` shows the text round trip is the identity on every grammar of the repository (391 IR texts).  A defect in `grammars/irops.hbnf` found and repaired on the way: a symbol and a string were phrase rules, so blanks inside them were skipped and `(type a (ref b))` read as one word; they are tokens now (`grammars/irtokens.hbnf`, `whitespace none`), and `ir/hbnf-ir.c` is regenerated.  Cost measured: none that shows (COBOL 12.9 s, 14.7 s before).  E2 (done 2026-12-23, after the gate below): the first real rewrites, both pure shape changes, as layouts: `layouts/nocompact` is `(field N partial) => (field N)` (`--no-compact`, and C's `--forks`) and `layouts/nooverlay` is `(alt ...) => nothing` (`--no-overlay`); `hbnf.adb` chooses which run from the flags, and each layout's C file is `cli/hbnf-layout-NAME.c` (`hbnf-layout-walk.h` is the walk they share).  Rust and Zig lost their compact flag (`Set_Compact`) and C's compaction loop and `Is_Overlay` no longer ask a flag: the marks and the alternatives in the tree say it.  **What a rewrite could not take over:** C still keeps `Compact_On` for one thing, how a field that breaks a true cycle is allocated (`c_seq_ref_cptr` against `c_seq_ref_ptr`: the output of `--no-compact` differs there, and the tree has no mark for a cycle, which is a property of how a backend holds a union), and `--no-overlay` still sets C's `By_Value_Small` and the force of `--overlay`; those are C's own idioms (the author's rule, 2026-12-21).  A gap the gate found: a union rule's fields were marked partial from the pattern, not from the tree, so `nocompact` did nothing for them; `(ref NAME partial)` is in the union node now, and the rewrite takes it away too.  The gate: `scripts/ident.sh` takes its option sets from `IDENT_SETS`, and ran the sets `--no-compact` (C, Rust, Zig, and Rust `--ast`), `--no-overlay`, both together, `--forks` and `--overlay` as well as the default seven: 6735 runs, 0 different.  E3 (done 2026-12-24, after the gate below): the choices of the person that change what a backend writes (`--spans`, `--parents`, `--ast`, `--ast-tools`, `--writer`) are the node `(options spans writer)` of the program (`HBNF_IR.Set_Option` from the command line, `HBNF_IR.Option` in the backends; `hbnf-ir(5)`); the four backends lost their `Set_Spans`, `Set_Parents`, `Set_Ast`, `Set_Ast_Tools` and `Set_Writer` and their variables, and read the installed program's options, so a layout can rewrite them like any node.  A text action that needs the spans (`Force_Spans`) is still the backend's own.  `--idref` and `--compare` are not options of this kind: they are parameters of C's `Emit` and decide `hbnf.adb`'s own routes, and stay so.  The gate: 10327 runs (the default seven option sets, and `--spans`, `--parents`, `--ast`, `--ast-tools` and `--writer` in each backend that has them, with `--no-compact --no-overlay`), 0 different.  Each step passes the 3136-run gate.
     - **What it cannot do yet, and why.**  A rewrite template holds strings and tags; a function of tags is raw C and a fact `tag.attr` is C only (`REFERENCE.md`).  So the decisions that need a computation (cycle breaking by the by-value graph, C's size estimates and overlay slots, the `tape` rewrite of `Tape_Layout`, the `tailq` and `rb` macros) stay in Ada and C until Core C4 gives a portable language for them (3.5).  The engine is for the rewrites that are patterns.
     - **Risks.**  (1) The generated layout parser is on the build's critical path: a bug in it breaks every run, so E1's identity test runs over the whole corpus before E2.  (2) Cost: a text round trip for each run; measured in E1 (the largest IR is `corpus/c/c11.hbnf`).  (3) `HBNF_MAX_REWORK` bounds a rewrite that does not stop; a layout must set it and fail with the rule named.
     - **Open for the author.**  (a) Same IR out as in (`R714`), as designed here, or a specialised form?  (b) Commit `layouts/NAME/layout.c` (as `ir/hbnf-ir.c` is) or build it from the grammar when hbnf is there?  The global rule says commit.  (c) Is E2 (`--no-compact`, `--no-overlay` as rewrites) the right first real rewrite, or would you rather start with `tailq` (C only, raw macros, so not before Core C4)?
3. [ ] **3.3 (decided by the author, 2026-12-23: "every language backend can take the IR, transform it however it likes, and the final output of the backend will be the textual representation of that IR in code of the desired language": a language is its own transforms of the program IR into a form shaped for it, then a printer that writes that IR as target text; nothing else decides the output; per-language naming and layout belong to those transforms, and the neutral IR keeps only language-neutral facts) Migrate `languages/` (C, Rust, Zig, Ada) + sister language Core C4 (`R703`–`R704`, `R710`):** Port C first (byte-identical gate), then Rust (smallest, 5,446 LOC), then Zig, then Ada (including status-return API `R396` and full backend parity) as rewrite grammars over the layout-shaped Parser IR, alongside Core C4 as a sister language (`languages/c4/`). Delete `hbnf_{c,rust,zig,ada}.adb`, `hbnf_wire-*.adb`, and retire the 71 `templates/*.tmpl` files (`R583`, `R608`). Replace `Guess_Language` with real target-language `grammar.hbnf` parsing (`R703`).
   - **What the engine of 3.2 can already do, measured before writing `languages/rust/` (2026-12-24; spike grammars, not in the tree).**  `=>` goes on in the live parse, so a rewrite of an inner node makes the rule around it give up and only the first one is rewritten.  `=>>` reads the text again from its start, so inner nodes are rewritten first and the node around them then matches them all: bottom-up rewriting needs no new syntax.  Ordering by number is a rewrite of a pair of neighbours under `%where { }`, with C functions that compare and swap; a repeated name takes a suffix through a `context` (`X`, `X_2`; `X_3` as the Ada writes it, instead of `X_2_2`, needs a C function that counts); `as` keeps the text of a whole repetition.  **Cost, which stops it:** `=>>` reads the whole text again for every rewrite, so a pass with a rewrite for each item costs the square of the text.  (Many small enums hide this: 640 of 10 variants take 0.19 s.)  With one 2048-variant enum (`grammars/bip39/japanese.hbnf`) the enum passes took 0.839 s of CPU against 0.264 s for the Ada, and sorting by one swap for each pair out of order did not finish in 200 s (it is one `qsort` in the branch).  The author, 2026-12-24: no performance regression; wait for the future pieces if need be.  So the enum passes and their loader are kept on the branch `languages-rust` and wait for a rewrite that rewrites bottom-up in one pass over the text (new syntax or new meaning: to be approved first).  A tag kept inside a group is not seen by the template.  A `%where` sees the text of its sequence so far, not only the element before it.
   - **The one-pass rewrite (the author, 2026-12-24; built in C).**  `-> template`: the rule yields the template as text and nothing reads it, so a printer can write target code in one pass over the IR; a tag over another rewrite holds the rewritten text.  The tree rewrite that reads its template again is now `->>`.  `REFERENCE.md`, "Rewrites".  `languages/rust/` (branch `languages-rust`) writes the Rust enums with it: byte-identical, and 22-25% less CPU time than the Ada printing on the BIP-39 word lists (0.280 s to 0.218 s on the Japanese one; C11 unchanged).  Scalar aliases, structs, lists, unions and the visit and fold functions followed (2026-12-24, on `main`): the Ada keeps only what the parser code must agree with and hands it to the pass as facts (the fields that break a cycle, `--spans`, `_alt`, the type of a value or a one-type union).  The walk of the %actions followed.  What `--ast` adds followed.  The parser bodies, the wrappers and `--writer` are printed by `languages/rust` too; what they say is still decided in `hbnf_rust.adb`, which builds Rust-shaped nodes for the printer.
     - **Tables of `languages/rust/ir.hbnf` to grammar (in progress).**  The visit/fold walk, the walk of the actions and `--ast` are made by the grammar, from copies of the types (`nodes.hbnf`); intermediate totals still carry the shared node table (2,912 lines before, 2,972 after; generated `.c`: 62,167 before, 90,883 after).  `--writer` and the shared node table remain to be moved once the neutral IR carries the rule-level facts it needs (`call` text/tree, core-type scans, alias targets), so total C + grammar lines drop when the shared table is deleted.
     - **Retiring Ada emitters (2026-12-29):** `1f9b184` and `050c076` stay on `main` (known limit: in Zig, copies of nested-rewrite text are not freed on non-arena allocators, to fix or retire with `hbnf_zig.adb`).  No further features are ported into the retiring Ada emitters (`hbnf_{rust,zig,ada}.adb`) while the `languages/` move is underway.
4. [ ] **3.4 Acceptance test — 5th language with zero Ada:** Add Go, Python, or Java strictly as a `languages/<lang>/` directory verified by corpus differential tests.
5. [ ] **3.5 (not a gate: the author, 2026-12-23, "we won't wait for C4; for now, everything we planned for C4, we will use C for" — so every mention of "until Core C4" above reads "with C as the jet language, now") Insert Core C4 between Parser IR and `languages/` (Tier-2 AST & Default Jet Language):** Once `layouts/` and `languages/` are built and proven over Parser IR, slot Core C4 (`c4-core.hbnf`, evolved from `corpus/c/c99.hbnf`) between layout-shaped Parser IR and target languages (`Core C4 -> C99/C++` near-identity; dynamic/GC targets map high-level structs/tunions/slices natively or from Tier-1 IR where cleaner). Core C4 becomes the default portable jet language (`%emit`/`%where`/`%bind`/`%action`/`%scan`) so `cpp.hbnf`, `xml.hbnf`, `cobol-copy.hbnf`, and `corpus/lisp` hooks become multi-backend automatically (`language C` stays opt-in).
6. [ ] **3.6 Build & packaging stage (`builders/`):** (a first `make` builder for C parsers is in `builders/make/`, see `IMPLEMENTED.md`.) Implement `build` directive, `hbnfversion`, `project.conf` grammar, `/usr/share` installation + project overrides (`R610`–`R618`, `R634`, `R715`, `R718`–`R720`), and builder grammars (`standalone`, `make`, `cmake`, `cargo`, `autoconf`, `ninja`, Python/Node packagers).
7. [ ] **3.7 Self-hosted front-end readers (`R722`–`R724`):** (block templates are to be said in `hbnf.hbnf` with a back-reference, in the layer that keeps blanks: `tpl-block = ( 3*"\"" ) as F hws nl *( !( hws $F ) tpl-line ) hws as M $F`, a `tpl-line` being blank, a lone splice, or pieces of `%%{`, `%{...}` and text; `-"""` closes without the last line feed.) Replace `hbnf_grammar.adb` with per-dialect HBNF grammars (`ebnf`, `abnf`, `ybnf`, `hbnf`, etc.) + minimal epilogues linking Ada analysis/optimisation; add `--preserve` pretty-printer & historical styles.
8. [ ] **3.8 Compile-time lowering of `->>` (approved 2026-12-26):** no new syntax.  The template of `->>`, taken as its `Template_Parts`, is parsed against the rule when the grammar is compiled, the tags being typed holes, and becomes tree construction and subtree moves (tape writes under `layout tape`): no text is built and nothing is parsed again.  Rules that only factor (`neg` -> `of` -> `num`) are passed through, so no field name of a node appears in a grammar.  A template that cannot be that tree is an error at its line.  A tag used twice is cloned at the earlier uses and moved at the last.  Only a template that makes new text (`f(A)`, `A.attr`, a splice across a token boundary) is read again at run time.  All four backends.  *Gate:* `tests/consequence.sh`, error tests for bad structure and wrong tag type, ownership tests under ASan/UBSan and with the Rust, Zig and Ada compilers, times before and after on CPU 5.  Comes after `languages/rust/ir.hbnf` has lost its C tables and the small repairs to rewrites are done.
   - 2026-12-26: not lowered yet.  In C, a template of literals and tags is built once in the arena at exact size (400,000 rewritten conditions: 34 ms -> 20 ms, vs 9.6 ms written out on CPU 5).  Compile-time lowering still stands for the remaining >2x speed gap and compile-time structural/type checking of `->>`.
9. [ ] **3.9 Unified Tree Parsing & Rewriting (`AST -> AST` / `IR -> IR`, approved 2026-12-29; syntax locked 2026-12-29):** there is no seam between parsing text and parsing trees.  Bits and octets (`WIRE.md`), text, and trees (`HBNF_IR` rose trees, `layout tape`, typed grammar ASTs) are parsed with the same grammar operators (`a b`, `*x`, `[x]`, `|`, `/`, `-`, `as X`, `facts`, `%where`, `->`, `->>`, `=>`, `=>>`), compiled ahead of time to standalone C, Rust, Zig and Ada with zero external VM.  Locked surface syntax:
   - **Input mode header:** `input ir` (uniform `HBNF_IR` rose trees) or `input tree <grammar>` (typed ASTs of `<grammar>`).  Scoped strictly to tree-input grammars so existing text grammars' `any = 0x00..0x10FFFF` rules are unaffected.
   - **Node & child matching ("the dot goes in, the caret goes out", `REFERENCE.md` §6):** `op.(p1 p2 ...)` matches a tree node tagged `op` and its child sequence using existing operators (`a b`, `*x`, `[x]`, `|`, `/`, `-`, `as X`, `facts`, `%where`); single-child / path shorthand `op.x` equals `op.(x)` (e.g., `num."0"`, `neg.num`, `rref.call.frame`); `.(_ as Op *_)` matches a dynamic/wildcard op tag.  The same `op.(...)` / `op.x` form works on both LHS and RHS.  `^` stays exclusively **UP / OUT** (`$K^`, `^.name`, `=> grammar(^)`), `'c'` stays character literals, `( a | b )` stays **grouping**, `name(...)` stays **hyperrules** (LHS) and **template functions** (RHS), and bare `name` stays **grammar rules** (no collision with `ralias = ralias.(...)` or RHS `rs_boxing(O, N)`).
   - **Literal atoms:** `"..."` matches a literal atom's spelling (zero new sigil); when atom kind matters at the same position, write `sym."..."`, `str."..."`, or `num."..."`.  (`'sym` Lisp symbol quote is deferred unless real tree grammars show a need for it.)
   - **Structural wildcard** (after Lutz Mueller's newLISP `match`): `_` is the one single-node or atom wildcard, `*_` any number of siblings.  `any of (...)` is something else.
   - **Non-linear structural matching:** reuses the existing back-reference `$X` to require two subtrees or atoms to be structurally equal (e.g., `sub.(_ as X $X) =>> num."0"` directly without C helpers; deterministic structural equality rather than full bidirectional Prolog unification).
   - **String-atom descent:** tree rules descend seamlessly from a string or symbol atom directly into character or token rules.
   - **2x2 arrow matrix over trees:** `->` (tree to text), `->>` (tree to tree with compile-time structural/type checking and move-on-last-use / clone-on-earlier-uses ownership), `=>` (in-place tree rewrite, continue), and `=>>` (fixed-point tree rewrite, **bottom-up** by default so outer patterns match normalized subtrees in one pass without quadratic restarts).
   - **Lineage & credit:** **Prolog** (term matching, DCGs over terms; deterministic structural equality via `$X` rather than full Horn-clause search) and **Lutz Mueller / newLISP** (`match`, `unify`, `bind`, `ref-all` / `set-ref-all` over S-expression trees), alongside ANTLR tree grammars, BURG/iburg, and TXL/Stratego (`METACOMPILERS.md`).

### Phase 4 — Error Recovery, Performance, Constrained Decoding & Release

1. [ ] **Opt-in error recovery & Common Lisp restarts (`R450`):** Fail-fast stays default; add opt-in sync-point recovery and restart hooks.
2. [ ] **Performance & code-size optimizations:**
   - Merge & measure `HBNF_Lookahead.Branch_First` failing-trial precheck (8.6% of XML instructions, half-done).
   - Silent variants (`§26/64`) + XML benchmark ("readable AND fast").
   - Dead-rule and unused-token stripping (`R245`); shared per-rule save/backtrack boilerplate; reuse one list type per element type; optional as nullable pointer; variable-size choice nodes; list links in arrays (-25% JSON/TOML, -19% XML); `scan_qname` DFA fast path (4%); fuse `&legal` into scans (4.6%); move C runtime helpers into shared header; remove hidden Linux 5.14+ `MADV_POPULATE_WRITE` dependency.
   - Bench hyperrule compile-time expansion vs. runtime parameters on bounded domains.
3. [ ] **Constrained-decoding emitter:** Export HBNF grammars for LLM token-masking decoders.
4. [ ] **Stability policy (draft, for the author's sign-off):** `0.9.x`: the core BNF/ABNF/EBNF syntax and the `hbnf_ctx` C API settle; a breaking change needs a migration note and a minor tag that warns before removal.  `1.0`: Core Semantics (`REFERENCE.md`), the C API (`--header`, `--prefix`) and exit codes follow SemVer; newer features are marked experimental until promoted; a conformance suite of Core Semantics independent of the self-hosted grammars.
5. [ ] **Error recovery timeline (draft):** today: input spans on nodes, `err_pos`/`err_line`/`err_col` with a caret, `runtime/hbnf_conf.c` reads on after an error.  `0.9.x`: sync-set recovery for statements and lists (`%recover`), several diagnostics a run, context and scope rolled back.  `0.10`, after 3.9's origin tracking: lossless `ERROR` nodes over unparsed spans.  `1.0`: restarts, to investigate, preferred as state-machine rewrites over tree or tape, with rollback invariants in Core Semantics.
6. [ ] **Quiet benchmarks, CI & Packaging:** Run `sh bench/tokens.sh` and quiet-machine `bench/libs.sh`, `bench/cspeed.sh`, `bench/scalar.sh`, `bench/run.sh` (probe 8.4–9.6 ms before/after) → `sh bench/update-docs.sh`; update `USENIXSUBMISSION-v2.md`; add granular per-item CI reporting + s390x gdb diagnostics; verify `buildabook` and harness config parsers use current HBNF without `mustache-ada`.

---

## 5. Open Questions Waiting for the Author

### A. Notation & Specification Briefings (`Q18`–`Q21`)

1. **`Q18` — Dot `.` wording:** Per-file namespaces are rejected (`R523`), and `.` is strictly island scope (`include ... as x`). Confirm manual wording explicitly restricts `.` to islands only.
2. **`Q19` — String/bit slice syntax:** Final spelling and argument order for string slices (`@K:N` vs. `:bits@offset`) and whether unit suffixes (`name@4B:4B` for `b`/`B`/`c`/`W`) should be built (`R350`).
3. **`Q20` — Per-function library headers:** Should generated parsers include system headers (`<zlib.h>`, `<openssl/...>`) directly or HBNF wrapper headers?
4. **`Q21` — C standard target (settled by the build, 2026-12-11):** C99 with GNU extensions (`gnu99`), also built as C++ (`gnu++11`): `_Thread_local` is now `__thread`, which both accept; `tests/std.sh` is the gate.  Say if C11 is wanted instead.

### B. Pipeline & Architecture

5. Do generated tables (`corpus/c/cpp-gnu.hbnf`) and native C inside `cpp.hbnf` count toward the 5,000-line soft limit per grammar?
6. Order of the C++ standard versions?  (The sequence is settled: Path 1, §4.)
7. Do language-specific layouts and builders nest under `languages/<lang>/` (`R614`)?
8. Should `ast` and `tape` become `layouts/` rewrite-grammar directories alongside `tailq` and `rb`?
9. Does Stage 2 (`layouts/`) output the same IR format or a specialized IR (`R714`)?
10. Does Stage 4 (`builders/`) read the same IR as Stages 2–3 (`R716`)?
11. Should `hbnf` load `languages/` via `dlopen` (`.so`) for normal installs with a static bootstrap build, or link `languages/*/language.o` statically at build time?

### C. Syntax & `--idref` Open Items

12. **Keyword spellings without `%` (`CONTEXTS` §10):** Which spellings replace `%label`, `%num`, `%action`, `%where`, `%bind`, `%emit`, `%scan` (if any)?
13. **Labels (`CONTEXTS` §16):** Should `name:` lines that set rule context be added?
14. **Slash `/` in `<...>` rule names (`§26/71`):** Add `/` to the characters permitted inside `<...>` names (`R606`) for names like `<pdp64/16>`?
15. **`--idref` decisions:** Abstract `emit(type, ptr, len)` callback vs. OpenBSD `imsg`; global monotonic `objid_t` vs. per-type ID namespaces; linear `*_find()` vs. generated RB/hash; flat `struct config` vs. per-type tables.

### D. Benchmarks & XML

16. Is *"fastest conforming XML parser"* the headline claim, or should tape and typed-tree timings be stated separately?
17. Should benchmarks run with Transparent Huge Pages (THP) both off and on?
18. Can the background workload on cores 0–4 be paused for one 30-minute quiet benchmark window (`libs.sh`), and is *"only XML benchmarks"* (`R577`) one-time or standing?
19. Silent variants (`§26/64`) and rewrite rules: before or after the `Branch_First` failing-trial work?
20. Which non-C backend should be restored for conforming XML first (Rust, Zig, or Ada)?

### E. Left in the Air (Exploratory — Parked Until Author Decides)

- Tree-sitter parity as a long-term goal; DFA emission (`R127`); RB-tree vs. hash table interning (`R68`); W-grammar cycle detection / lazy instantiation; `CSTRING` stdlib sugar; railroad-diagram EBNF extensions; Ada emitted char-subtype container package; arena zeroing vs. validity bit; `hbnfconf.o` object name; `astbnf` historical demo file; external repo integrations (`soja` IRC/soju, watchers cJSON replacement, telegram parser).

### F. Keyword Word Boundary (`§26/34 & 51`) — [resolved 2026-12-12, option (c)]

1. **Resolved (2026-12-12, option (c)):** see Phase 0 item 2 and §3.1 — the word boundary is enabled by default in `hbnf` dialect and off in `dialect abnf`.

---

## 6. Rejected & Superseded Decisions (Do Not Re-Litigate)

| Topic | Disposition & Decision Row |
|---|---|
| `commonconf` stdlib name | **Replaced** by `obconf.hbnf` (`R207`). |
| Per-file `.` namespaces | **Rejected** (`R523`). `.` is strictly island scope (`include ... as x`). |
| All-equal `::=` / `:=` / `:` / `=` in HyperBNF | **Replaced** (`R376`): `=` rule, `:=` hyperrule, `::=` domain; all-equal survives only under `dialect bnf`. |
| Separate `astbnf` tool | **Folded** into `hbnf` (`R40`, `R44`). |
| `name:type` rule syntax | **Rejected** (`R6`). (`:` is bit-width `ttl:8` in wire rules.) |
| Refusal messages & pointers | **Rejected** (`R470`). |
| Custom Alpine `fpc` / `odin` / `vlang` aports | **Retired** (Alpine ships them natively). |
| External `mustache-ada` dependency | **Retired** (replaced by built-in `HBNF_Template`, itself scheduled to retire in Phase 3, `R583`, `R608`). |
| `%emit` as primary backend code-gen mechanism | **Superseded** by `->`/`->>`/`=>`/`=>>` rewrite grammars (`R711`; `%emit` stays for small inline values/tapes). |
| Pivot away from HBNF grammars to Python | **Rejected** (`R572`). |
| Named-field tree constructor `->> (rule field: value ...)` | **Rejected 2026-12-26:** puts the names of a node's members and the factoring rules into grammars, fits lists, enums, unions and `layout tape` badly, and invites use after move on a tag used twice.  Lowering `->>` as written instead (3.8). |
| Typed structs or a node-type declaration between `languages/` passes | **Bespoke typed C struct ABIs remain rejected; no-inter-pass-AST conclusion superseded 2026-12-29 by 3.9:** the 2026-12-26 `corpus/c/c99.hbnf` timing (~0.11 s at `15f40a5`) measured only S-expression serialization overhead, not the expressiveness cost of simulating multi-pass tree transforms with single-pass text grammars and C lookup tables.  Inter-pass `AST -> AST` / `IR -> IR` transforms now proceed under **3.9 (unified tree parsing & rewriting)**, operating over `HBNF_IR` rose trees and typed ASTs without bespoke per-pass C struct ABIs. |
| `?` / `?!` membership operators | **Replaced** by `in` / `not in` (`R647`; old spellings refused). |
| Postfix `b?` optional & infix `a & b & c` unordered | **Rejected** (`R651`, `R660`): optional stays `[b]`, unordered is `all of ( a b c )`. |
| Removal of the term "jets" (`R352`) | **Withdrawn** (`R713`): "jets" stays as a term of art. |
| IMP72 as an HBNF corpus target | **Cancelled** (`corpus/imp72/README.md`): IMP72 gets its own compiler. |
| Refusing foreign jets in backends of another language | **Rejected for now (2027-01-01):** only the `{}` boundary is read; the author writes the target's language.  Revisit when there is a grammar for each. |
| Requiring every grammar to emit every language | **Rejected (the author, 2027-01-01):** a grammar may emit one language only; the OpenBSD `parse.y` replacements are expected to be C only.  Another language that builds a compatible `.o` to link in is welcome later, not owed. |
| A recursion depth limit | **Rejected (2027-01-01):** tail calls and iteration where possible; no arbitrary cap. |
| Forbidding `uN`/`iN` of other than powers of two | **Rejected (2027-01-01):** 18-bit and 36-bit code needs them; widen and range-check. |
| Dropping the missing OpenBSD daemons | **Rejected (2027-01-01):** all twelve stay, as proof of a yacc superset. |
| Relaxing `ident.sh` while a backend is moving | **Rejected (2027-01-01):** strict until `hbnf_rust.adb` is gone. |
| Abandoning Core C4 | **Rejected (2027-01-01):** kept; its library and IR parity are to be specified. |
| Bare `_` as the white-space element | **Rejected (2027-01-01):** `ws` and `[ws]` stay; `_` is the 3.9 tree wildcard. |
| Generated parsers free of any licence | **Refined (2027-01-01):** the runtime text imposes none; a generated parser carries its grammar's licence. |
