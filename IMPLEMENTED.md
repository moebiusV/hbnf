# HyperBNF — Grand Unified Implemented Feature List

> **Baseline:** `main` (`35603f4`) · **Purpose:** Complete, verified `[x]` inventory of everything already implemented in HyperBNF (`libhbnf`, `hbnf`, backends, wire layer, layouts, shipped corpora, tests, and packaging). For remaining engine work see [`ROADMAP.md`](ROADMAP.md); for grammar-specific plans see [`corpus/PLAN.md`](corpus/PLAN.md).

---

## 1. Grammar Notation, Dialects & Core Engine

- [x] **Multi-dialect front end:** `--dialect=bnf|ebnf|abnf|ybnf|hbnf` and `dialect` file directive supporting BNF, EBNF, ABNF (RFC 5234 / 7405), YBNF (yacc), and HyperBNF in one reader (`hbnf_grammar.adb`).
- [x] **Rule definition operators (`R376`):** `=` ordinary rule, `:=` parameterised hyperrule, `::=` domain/metarule (`::=`, `:=`, `:`, `=` accepted interchangeably under `dialect bnf`).
- [x] **Alternation, choice & overrides:** Ordered choice `|`, unordered union `/` (with `--lint` flagging `|` eligible for `/`), ABNF incremental alternatives `=/`, and later `=` overriding earlier definitions.
- [x] **Modular includes & core libraries:** `include "file"` (read once), rule overrides, shipped `grammars/ascii.hbnf` (C0 controls, `SP`, `HT`, `HTAB`, `DEL`, `DQUOTE`) and `grammars/common.hbnf` (RFC 5234 App B.1 classes `DIGIT`, `ALPHA`, `ALNUM`, `LOWER`, `UPPER`, `HEXDIG`, `BIT`, `CHAR`, `CTL`, `VCHAR`, `OCTET`, `WSP`, `CRLF`).
- [x] **Character, numeric & string terminals:**
  - Numeric terminals `%b`/`%d`/`%o`/`%u`/`%x`, dotted concatenation (`%d13.10`), order-insensitive ranges (`'a'-'z'`, `%x20-10FFFF`), character literals `'c'` with `'\'` unescaped backslash (`§26/2`), and C numeric literals.
  - String prefixes `i"..."` (case-insensitive), `s"..."` (case-sensitive), `r"..."` (regex strings), and file-level `sensitivity string %i|%s`.
  - Full UTF-8 decoding across C, Rust, Zig, and Ada rejecting overlong forms, surrogates, and values past `U+10FFFF` (`tests/utf8.sh`).
- [x] **Repetition, optionals, negation & subtraction:** `n*m x`, `*x`, `1*x`, `[ x ]` optionals, `n#m x` comma-separated lists (`tests/commalist.sh`), character-class negation `~class`, token/phrase subtraction `a - b` (including literal operands `§26/14`).
- [x] **Lookaheads, anchors & column predicates:**
  - Positive `&x` and negative `!x`, including lookaheads over sequences (`!( a b )`, `§26/3`) and character-literal lookaheads (`!'b'`, `&'c'`).
  - Character-rule lookahead `Iter` scanners across all 4 backends (`§26/22, 29`, `tests/scanlook.sh`).
  - Built-in zero-width line anchors `bol` and `eol`.
  - 0-based column predicates `where (col ...)` across all 4 backends (`tests/column.sh`, `R632`).
- [x] **Whitespace, visibility & progress safety:** `whitespace ws` / `whitespace none`, `hidden` directive over both text and structure-building rules (`§26/4, 5`, `tests/hidden.sh`), user `ws` override fix (`R676`), guaranteed termination on nullable repetitions (`tests/schema.sh`).
- [x] **Recursion & parsing optimizations:**
  - Direct left recursion across all 4 backends.
  - Tail right recursion lowered to loops (`2740eed`).
  - Operator-precedence ladder fast path (`--no-ladder`, C).
  - Shared-beginning factoring (`HBNF_Lookahead.Factor`, `--no-factor`).
  - Greedy-repetition check seeing through `A - B` and `!( guard )` (`cb37c38`, `2740eed`).
- [x] **Parameterised W-grammar hyperrules:** Rule parameters, bounded domains (`binary(N in 1..17)`), pattern arguments (`phrases("SIZE" "ERROR")`), literal joins (`"END-" + K`), indentation/column tracking (`%num`, `%spaces N`, `%col`), `%start` root pinning, `<prose-val>` placeholders.
- [x] **Shared beginnings are read once before `eol`, `bol`, `!x` and `&x` (`§26/48`, first half, 2026-12-12, `tests/factor.sh` `ladder-look`):** `e = x 1*( op x ) | x !"~"` no longer reads `x` twice at every level.
- [x] **An empty repetition leaves the blanks alone (`§26/47`, 2026-12-12, `tests/blanks.sh`, all four backends):** `word *tail eol` holds where the word ends, whatever the white space takes.
- [x] **Parser IR, step 1 (roadmap Phase 3.1, 2026-12-15, `tests/ir.sh`):** `hbnf G --backend=ir` prints the tree of the rules as S-expressions (`hbnf_ir.adb`; format: `grammars/irops.hbnf`, `man/hbnf-ir.5`, reader `ir/hbnf-ir.c`); the C generator does not use it yet.
- [x] **Whole-word literals (`§26/34 & 51`, option c, 2026-12-12, `tests/boundary.sh`, all four backends):** a letter-led literal of two or more characters in a phrase rule matches only as a word; token rules, one-letter literals and no-whitespace grammars as before.
- [x] **Zig reads a shared beginning once in a rule that owns boxes (`§26/52`, 2026-12-12, `tests/zignest.sh`, Zig):** the exponential nesting is gone (JS `[[[[1]]]]` depth 8: 757 ms to 21 ms); a failed rest's boxes are freed one field at a time, leak-checked.
- [x] **Fork resume (`--forks` through context blocks, 2026-12-12, `tests/forks.sh`, C):** a retried rule's later `%bind`, `as`, `in`, `within`, `%scope(N)` and `%import` no longer switch the fork off; the mark takes back what the abandoned reading did, scopes it made included.
- [x] **C++ ambiguity measured, `corpus/cpp/slice/ambig.hbnf` (2026-12-12, `tests/cpp-ambig.sh`, C):** declaration-or-expression statements settled by lookups in named scopes (27 of 28 as the standard demands); the `--forks` limit and the delayed class body recorded.
- [x] **Named scopes, `%scope(N)` `within` `%import` (Phase 2 item 3, 2026-12-12, `tests/scopes.sh`, C):** a tree of scopes for the names of a `context`: opened and reopened by name, kept after their end, qualified lookup, `using namespace` and base classes; a guess that gave up leaves nothing.
- [x] **Annex A surface notation, `X-seq` `X-list` `X-opt` (`R594`, 2026-12-12, `tests/annex.sh`, all backends; reader only):** an undefined name so ending is `1*X`, `X *( "," X )`, `[ X ]` where it stands.
- [x] **Enum-typed bit fields, `sub:4 of op-code` (`§26/70`, 2026-12-12, `tests/wire.sh` `enumf`, all four backends):** the field is the enum of a text rule, values it has no word for are refused, the writer as well.
- [x] **Strict C17 C (2027-01-02, `tests/strict.sh`):** the engine writes no GNU extension that `-std=c17 -pedantic` refuses (no statement expressions, `__typeof__` or struct of no members); every grammar of `corpus/` and `grammars/` builds so under gcc, clang and clang's Microsoft mode, but five whose own C is not strict (`--lint` says so).  MSVC itself is untested.
- [x] **Value refinements, `x where ( v <= 65535 )` (2026-12-12, `tests/value.sh`, all backends):** the number an element matched is tested after it; with `col` in one condition.
- [x] **Numbers in range (C 2026-12-20; Rust, Zig and Ada the same day; `tests/numbers.sh`):** an `int`, `iN` or `uN` whose digits do not fit its type is not matched (an alternative after it may be), in the four backends; an unsigned one takes no `-`.  Before this, C read a wrong value, Rust panicked, Zig read 0 and Ada raised `Constraint_Error`.
- [x] **Glue, `a + b` (2026-12-12, `tests/phrase/glue.hbnf`, all backends):** nothing is skipped between a literal or rule name and the one before it, in a phrase rule: `call = word + "(" int + ")"`.
- [x] **Token or phrase, and `phrase NAME ...` (`§26/37`, 2026-12-12, `tests/phrase.sh`, all backends):** a rule of only plain text is a token with or without an option or group in it; `phrase` names rules (and every instance of a hyperrule) that skip white space between their parts.
- [x] **A pattern instance is named after the rule that calls it (`§26/7`, 2026-12-12, `tests/pattern/ok_fold.hbnf`, all backends):** `strong = marked("**")` makes `strong` the node type; an instance used in two places keeps the name made from its argument.
- [x] **A lookahead sees the blanks before it (`§26/46`, 2026-12-12, `tests/blanks.sh`, all four backends):** tested where the element before ended and again after the blanks.
- [x] **The blanks as an element (2026-12-12, `tests/blanks.sh`, all four backends):** where a rule writes the name of its file's `whitespace` rule, the parser reads the blanks that stand there (no skip before them), `ws as K` keeps them, and a `$K` of such a capture is not preceded by a skip.  A root rule that begins with it sees the first blanks of the input.
- [x] **Back-references & up-references:** `x as K` capture, `$K` match (preserving case-sensitivity of captured element, `§26/24`), `$K^` and `$K^R` up-references, cross-alternative group captures (`§26/25`), root-rule frame initialization (`§26/55`).
- [x] **Islands & grammar switching (Phase 1):** `include "file" as x`, scoped `x.rule`, explicit host escape `^.rule` / `^.^.rule` / `^.sql.rule` (`tests/upscope.sh`), lookaheads on scoped names (`§26/58`), hyperrules inside guests (`§26/27`), and `=> grammar(x)` Phase 1 (whitespace-rule switching across all 4 backends).
- [x] **Contexts & Facts:** `context`, `x in S` / `x not in S` (chained tests `x in X not in Z`, written sets `x in ("a" "b")`; legacy `?`/`?!` refused per `R647`), `%bind`, `%scope`, `=> set += tag` / `-= tag`, rule facts `=> tag.attr = tag2`, counting facts (`=> tag.attr += K` / `-= K`, `%where (tag.attr <op> K)`, `HBNF_COUNT`/`HBNF_INC`/`cx_fact_count`/`cx_fact_inc`), and committed scope exit enumeration (`%exit(ctx as N [where N.attr <op> K]) { ... } | %action | %where`, with `scope_end` outer-fact survival and shadowing isolation) across all 4 backends (`R686`, `R690`, `R698`, `tests/scope-facts.sh`).
- [x] **Set-logic & combinatorics (`R640`–`R689`):** `one of ( ... )` (preserving written order while lifting prefix-shadowed literals, `R670`), `all of`, `some of`, `any of`, `( ... ) choose k`, `( ... ) permute k`, `C(S, k)`/`P(S, k)`/`Cr`/`Pr`, `a intersect b`, with unlimited member count (`R689`) across all 4 backends (`choose ... with replacement` is C-only).
- [x] **Rewrites (`R624`, `R693`, `R698`):**
  - Tree rewrite `-> template` (AST across all 4 backends; tape in C with inline rewrite storage `HBNF_TAPE_INLINE`).
  - Inline continue rewrite `=> template` (in-place continuation in C; full restart in Rust/Zig/Ada).
  - Full rewind rewrite `=>> template`.
  - `hidden` / `hiding` blue-paint non-self-expansion (`R694`, C-only), multi-tag template functions (`R691`, C-only), and rewrite-chain error origin stacks (`R665`, `R670`, C-only).
- [x] **Target-language jets (`R699`–`R702`, `R713`):** `%scan{}`, `%where{}`, `%bind{}`, `%action{}`, `%emit{}` + typed rule heads `name :: Type = ...` + `rollback{}`, preamble `{ }` and epilogue `{ }`, emitted as written in all 4 backends.
- [x] **Local ambiguity & daemon config modes (C):** Single-sequence local `--forks` (`tests/forks.sh`), `statements` (brace-counted statement-at-a-time parsing), `macros <rule>` (`$name` config-statement expansion), keyword tables, `prefix` / `prefix none`.

---

## 2. Wire & Binary Layer (`WIRE.md`)

- [x] **Bit-field & octet syntax:** Fixed widths `name:N`, signed `name:Ns`, explicit bit offsets `version@0:4`, dynamic widths `name:[expr]`, `*u8` octet payloads, guards `?( expr )`, enum literals `"icmp"@1`.
- [x] **Mixed text & bit grammars:** `bitsof` bridging text representations and binary encodings in one file; `--root` honored on bit-only grammars (`§26/69`).
- [x] **Four-backend binary codecs:** Generated readers and byte-exact writers in C, Rust, Zig, and Ada (`hbnf_wire-{c,rust,zig,ada_lang}.adb`), plus `%emit` hooks on write (checksums, C).

---

## 3. Backends, Layouts, Tooling & Runtime

- [x] **Library + CLI split:** `libhbnf` static Ada library (`libhbnf.gpr`) + thin `hbnf` CLI (`hbnf.adb`).
- [x] **Zero external runtime dependencies:** Built-in Mustache renderer `HBNF_Template` (generated from `grammars/template.hbnf`) replaced external `mustache-ada`; `libhbnf` depends only on the GNAT runtime.
- [x] **Checked allocation in generated C:** rewrite, context, frame, statement and writer code allocates through `runtime/hbnf_skalibs.c` (skalibs' `alloc` and `stralloc` functions under their ISC notice, plus calls that never return NULL and never wrap a size); only a parser that uses them includes `hbnf_skalibs.h` and links the file, never `-lskarnet`.
- [x] **Five emitters:** C (warning-free under `-Wextra -Werror` on gcc and clang, `35603f4`), Rust, Zig, Ada, and Tree-sitter (`grammar.js`).
- [x] **Output layouts:**
  - `ast`: default typed tree across C, Rust, Zig, and Ada; C supports compact overlaid union nodes (`--no-overlay`), value-held small structs, and arena rewind on failed alternatives (`--no-unwind`, `§26/62`).
  - `tape`: flat 64-bit word tape (`runtime/hbnf_tape.h`), including lookahead rollback (`§26/17, 63`), context marks (`§26/35–37`), and inline rewrites (`R629`–`R630`) (C-only).
  - `tailq` and `rb`: BSD `<sys/queue.h>` and `<sys/tree.h>` macro layouts (C-only).
- [x] **`parse_text_n` (C):** the generated parser takes the length of the text, so a NUL is a byte like another (a list of strings, a file with a NUL); `parse_text` is the call with `strlen`, and every grammar has both (`tests/parsen.sh`).  A grammar with rewrites still reads a text that ends at its first NUL.
- [x] **Serializers, printers & diagnostics:**
  - `--idref` flat id-referenced C serializer (`serialize_tree`) and single-pass decoder (`decode_<rule>`) for privsep daemons.
  - `--writer` whole-document pretty-printer and `printconf` output.
  - `--ast-tools` (`dump_<root>` with 16-bit kind tables, `§26/61`), `--views`, `--paths` (rule stack + rewrite chain).
  - SSE2 ASCII fast scans and string views by default.

---

## 4. Backend Feature Parity Matrix (`main` `35603f4`)

| Capability | C | Rust | Zig | Ada | Tree-sitter | Verified Notes |
|---|:---:|:---:|:---:|:---:|:---:|---|
| Core ABNF/EBNF/BNF/YBNF, char rules, UTF-8, `a - b` | Yes | Yes | Yes | Yes | Partial | TS drops lookaheads & bit fields |
| Direct LR & tail right recursion (`2740eed`) | Yes | Yes | Yes | Yes | Yes (LR) | Indirect LR (`R168`): written into the rule it recurses through until direct, with a warning (2026-12-12, `tests/leftrec/indirect.hbnf`) |
| Shared-beginning factoring (`Factor`) | Yes | Yes | Yes | Yes | N/A | Off on first-byte dispatch / leading block (`§26/48`) |
| Operator ladder fast path (`--no-ladder`) | **Yes** | No | No | No | No | C-only |
| `where (col ...)`, `bol`/`eol`, lookahead `Iter` | Yes | Yes | Yes | Yes | No | All 4 backends |
| `as K`, `$K`, `$K^`, `$K^R`, `^.rule`, islands `as x` | Yes | Yes | Yes | Yes | Partial | Bounded `g.rule in $R`: C only (`tests/inside.sh`); `charset` unbuilt |
| Switch `=> grammar(x)` (`ws`, token rule and phrase rule overrides) | Yes | Yes | Yes | Yes | Refused | Token rule override: `tests/switch/tok.hbnf`, `tok-hid.hbnf`; `=> grammar(^)` returns to the including grammar; phrase rules become a choice of the host's and the guest's (`tests/switch/phrase.hbnf`) |
| Contexts (`in`/`not in`, `%bind`, `%scope`, `+=`/`-=`), Counting Facts & `%exit` | Yes | Yes | Yes | Yes | Dropped | All 4 backends (`tests/scope-facts.sh`); `scope_end` preserves outer facts/counts |
| Set-logic (`one`/`all`/`some`/`any of`, `choose`, `permute`, `intersect`) | Yes | Yes | Yes | Yes | Refused | `choose ... with replacement` C-only; Ada refuses `i"..."` in written set |
| Rewrites `=>` (continue) & `=>>` (rewind) | Yes | Restart | Restart | Restart | Refused | Rust/Zig/Ada restart from byte 0 (`O(n^2)`); `hidden`/`hiding`, template funcs, error chains C-only |
| Tree rewrite `->>` | AST+tape | AST | AST* | AST | Refused | *Zig refuses `->>` with frames/switches/bits |
| Text rewrite `->` | AST | AST (no facts or functions) | AST (the same) | AST (the same) | Refused | The rule yields the template as text (member `str`); a tag over another rewrite holds the rewritten text, all four backends; a template may name the rule's number parameters, all four backends |
| Jets (`%scan`, `%where`, `%bind`, `%action`, `%emit`) | Yes | Yes | Yes | Yes | Dropped | All 4 backends (`R699`–`R702`) |
| Layouts (`ast`, `tape`, `tailq`, `rb`) | All 4 | `ast` | `ast` | `ast` | N/A | `--layouts=DIR` flag dead (`hbnf.adb:283`) |
| `--forks`, `statements`, `macros`, `--views`, `--idref`, arena, SSE2 | **Yes** | No | No | No | No | C-only |
| Wire/bit rules (read & write) | Yes | Yes | Yes | Yes | Refused | `%emit` on write C-only |

---

## 5. Shipped Corpora, Conformance Suites & Infrastructure

### Data & Markup Grammars
- [x] **JSON** (`corpus/json/`): 14–17 rules (`ast` and `%emit` tape), diff-tested against Python `json`, benchmarked vs. `simdjson`/`RapidJSON`.
- [x] **TOML 1.0** (`corpus/toml/`): 45–46 rules vs. 124 ABNF, 208/208 valid `toml-test`, diff-tested against Python `tomllib`, all 4 backends.
- [x] **YAML 1.2** (`corpus/yaml/`): indentation arithmetic in grammar, 308/308 valid + 89/94 invalid YAML test suite, diff-tested against PyYAML, all 4 backends.
- [x] **XML 1.0** (`corpus/xml/`): 34/34 well-formedness conformance (`bench/xml-conformance.sh`), `ast` and `tape` (C).
- [x] **HTML** (`corpus/html/`): differential-tested against `html5lib`.
- [x] **CSS** (`corpus/css/`): CSS Syntax Level 3 + Selectors Level 4, diff-tested against `tinycss2`.
- [x] **GraphQL** (`corpus/graphql/`): Oct 2021 executable + type system in 54 rules vs. 99 spec productions, 145 good / 145 bad across all 4 backends.
- [x] **SGML** (`corpus/sgml/`): ISO 8879 DTD declarations, SGML declaration, and instance markup.
- [x] **Markdown → Typst** (`corpus/markdown/`): CommonMark subset with tables.
- [x] **Mustache** (`corpus/mustache/`): template grammar with closing-tag back-references (`$K`).

### Programming Languages & Shells
- [x] **C family** (`corpus/c/`): `c79` (checked on UNIX/32V source tree), `c89`, `c99`, `pcc99`, `gnu99`, `c11` (measured against `gcc -fsyntax-only` & SQLite amalgamation).
- [x] **C Preprocessor** (`corpus/c/cpp.hbnf` + `cpp-gnu.hbnf`): `#`, `##`, `__VA_ARGS__`, `__VA_OPT__`, `#if`/`#elif`, `#include`/`#include_next`/`#import`/`#embed`, `#pragma once`, `_Pragma`, `#line`, `__LINE__`/`__FILE__`/`__COUNTER__`/`__DATE__`/`__TIME__`, digraphs, trigraphs, line splices, painted `hiding` tokens, 400+ GCC 16.2 predefined macros/feature checks (`tests/cpp.sh`: 1,246 checks; 385/565 `gcc.dg/cpp` files identical to GCC 16.2; C-only).
- [x] **COBOL** (`corpus/cobol/`):
  - Free-format core (`cobol.hbnf`, 438 lines): 4 divisions, nested programs, `FILE-CONTROL`, `SPECIAL-NAMES`, `REPOSITORY`, levels 01–49/66/77/88, `VALIDATE`, XML/JSON verbs, 40+ verbs, `any of` data clauses, `"END-" + $K` terminators — **0 NIST free-format failures**, 2 GnuCOBOL scan gaps.
  - Fixed-format overlay (`cobol-fixed.hbnf`, 49 lines): cols 1–6/7/72+ across all 4 backends — **1 NIST fixed gap** (`NC205A`).
  - First-slice `COPY`/`REPLACE` (`cobol-copy.hbnf`, 178 lines, C-only, 17 tests).
- [x] **JavaScript** (`corpus/js/`): ECMAScript 2023 Script & Module goals in 152 rules vs. 303 spec productions, ASI via `eol`, diff-tested against V8 / `test262`.
- [x] **ALGOL 60** (`corpus/algol60/`): 47 rules vs. 108 Report BNF rules.
- [x] **POSIX Shell** (`corpus/posix/`): spec-faithful grammar diff-tested against `dash`.
- [x] **Lisp formatters and lint rules as rewrite grammars** (`corpus/lisp/`, C-only): Scheme, Racket, Emacs Lisp and Common Lisp (one shared `lisp-fmt.hbnf`, one small file per dialect), a rewrite of sift's formatter; matches sift's golden fixtures and 68 unit-test pairs, leaves sift's own 175 files unchanged, and passes a sweep of 7,171 real files (`tests/lisp-fmt.sh`); three of sift's simplify lint rules (eta-reduction, beta-reduction, let-simplification) as patterns with fixes; sift's unused-binding, unused-argument and duplicate-binding (its 24 cases), sift's practice rules for Scheme (11 rules, with fixes) and 52 more (whitespace, comments, parens, bodies, naming, scheme, ergonomics, Guix, sxml, gexp, call-arity, unused-definition, unused-import, literal arguments): 63 rules passing sift's own 358 Scheme cases, about 950 lines of C in five `lint-*.inc` files; and a shadowing rule written with `context`/`%scope`.  Formatter options `dangling`, tabs, `blank-lines: one`, `brackets`, `comment-align` and `sort` are done (flags of the driver), and text in Latin-1, EUC-JP, Shift_JIS, GBK and Big5 is formatted byte for byte; project `indent-rules` and the indentation width are flags too; the command line and `sift.yaml` are read by generated parsers (`lispfmt`). `lispfmt` also runs sift's lint rules (four grammars compiled in: `scheme-scope`, `scheme-pat`, `scheme-shadow`, `scheme-lint`) with the commands `lint`, `check`, `fix`, `ci`, `list-checkers`, `explain`, `--write`, `--stdin`, `--severity`, `--format=text|json|github` (`corpus/lisp/tests/commands`).

### Protocols, Utilities & OpenBSD Daemons
- [x] **RFCs & codecs:** RFC 3986, 5234, 5322, 9112 (`corpus/rfc/`); BIP-39 10 word lists (`corpus/bip39/`); Bech32 & Bech32m (`corpus/bech32/`); ZNC log transducer (`corpus/znclog/`, 30,000 fuzzed cases); wire packet demos (`tests/wire/`).
- [ ] **OpenBSD `obconf` daemons** (`grammars/`, `bindings/`, `tests/bytetest/`): 9 grammars on disk (`bgpd`, `dhcpleased`, `httpd`, `ldpd`, `ntpd`, `pfctl`, `relayd`, `snmpd`, `unwind`); byte-identical harnesses currently on `ntpd` and `unwind`; `ospfd`, `smtpd`, `vmctl` and full 12-daemon drop-in parity plus `tape`/`ast` variants are queued in `ROADMAP.md`.

### Test, Benchmark & Packaging Tooling
- [x] **Warnings on in tests:** the suites compile generated C with `-Wall -Werror -Wno-unused-function` (`std.sh` checks its warnings itself), and `tests/warnings.sh` fails on a bare `-w` to a C compiler.
- [x] **Test suites (`tests/`):** Differential tests, round-trip checks, byte-identity suites, `check.sh`, `consequence.sh`, `setlogic.sh`, `column.sh`, `cpp.sh`, `cobol.sh`, `cobol-copy.sh`, `znclog.sh`, `emit.sh`, `wire.sh`, `layout.sh`, `tapecap.sh`, `upscope.sh`, `operators.sh`.
- [x] **Benchmark harness (`bench/`):** `run.sh`, `libs.sh`, `cspeed.sh`, `scalar.sh`, `notation.sh`, `tokens.sh`, `xml-conformance.sh`, Haskell/Raku/ANTLR/PEG/yacc/tree-sitter comparisons, `update-docs.sh` doc-table updater.
- [x] **Build & packaging:** `ada-toolchain` Docker image, Alpine Linux packaging (`aports`), static binary builds, `gprbuild`/`gnatmake` project files.
- [x] **Rules run by white space** (C only): a white-space alternative naming a rule of the tree is parsed wherever white space is skipped, so a preprocessor's directives and macro uses are handled between any two tokens of the C grammar (`tests/ws-rules.sh`). `corpus/c/gnu99-cpp.hbnf` is GNU C99 with its preprocessor in one parse (`tests/c-cpp.sh`).  A replacement that is a slice of what it replaced (a conditional's group) keeps its places.  `corpus/c/pp-cpp.c` writes such a program back laid out, its includes and macro uses unexpanded (`hbnf_source_span`).
- [x] **Block templates:** `"""` / `r"""` / longer fences / `-"""`, `%{tag}`, `%{tag.attr}`, `%{fn(a,b)}`, `%%{`, margin from the closing fence, splices alone on their line indented as a whole; all four arrows in C, `->>`/`=>`/`=>>` in Rust, Zig and Ada for blocks without a lone splice; templates are typed parts with source lines, and C adds literals by length.  `tests/heredoc.sh`; REFERENCE.md "Block templates".
- [x] **The `make` builder (`builders/make/`):** `project.conf` (`builders/project.hbnf`) is rewritten by a `->` grammar into a Makefile for a program whose parsers are written in C: committed parsers, `make regen-parsers`, `install`, `uninstall`, `clean`, `distclean`.  `man/hbnf-project.5`, `scripts/gen-builders.sh`, `tests/builders.sh`.  Only C and `make` so far (ROADMAP 3.6).
- [x] **CLI basics:** `hbnf -v` / `--version` prints the version; `--layouts=DIR` is read (it never matched before); generated Ada parsers read a text that starts at 1 in place instead of copying it (`8c7d594`).
- [x] **hbnf reads its own command line with a grammar:** `grammars/hbnf-cli.hbnf` (including `optarg.hbnf`) makes `cli/hbnf-cli.c`, linked into `hbnf.adb`; `--name value` works as well as `--name=value`, options may stand among the operands, `--` ends them, and an option that does not exist is refused with the number of its argument (it was ignored).  `-h`/`--help` print the usage.  `scripts/gen-cli.sh`, `tests/cli.sh`.
- [x] **`§26/50` Unicode range-table blowup (C):** a run of 32 or more one-code-point alternatives in a character rule is one class (`HBNF_Compilable.Set_Class_Merge`, `Cp_Atom.Extra`), tested by halving the sorted ranges; 700 ranges and a repetition were 122 MB of C and are 237 KB.  Small classes are generated as before.  Rust, Zig and Ada do not read a class of more than two ranges yet (they merge nothing).  `tests/unicode.sh`.
- [x] **`§26/21` NUL in the text of a rewrite grammar (C):** a rewrite that reads the text again (`=>>`) kept the length of the new text with `strlen`, so the read stopped at the first NUL, and an error was placed against the text cut short; the length of the made text and of the original are kept (`hbnf_rr_nlen`, `hbnf_rr_origlen`).  `tests/parsen.sh`, `tests/parsen/rewind.hbnf`.
- [x] **Names of the generated code (`R678`–`R684`):** `hyper_` is the default prefix of HyperBNF (`bnf_`, `ebnf_`, `abnf_`, `ybnf_` kept), a field that is a reserved word of its language takes the prefix (`hyper_int`), `-` becomes `_` with no counter, and a name that needs more than that, or that folds to another (`a-b`, `a_b`), takes a global counter (`_1`, `_2`).  All four backends, `tests/lexer.sh`.
- [x] **A context the caller owns (C):** `parse_ctx_new`, `parse_ctx_text`, `parse_ctx_error`, `parse_ctx_free` (`parse_ctx_define` with `macros`), `--header=FILE`, no writable engine symbol but the default context.  `tests/api.sh` (leaks, reuse, two threads, two parsers in one program).  `hbnf --version` names the revision of a build made by `scripts/ci-build.sh`.
- [x] **C99 and C++ clean C output (`R146`, `R147`):** casts on arena allocations, `__thread` for `_Thread_local`, no `goto` over an initialisation, no duplicate definition (`hbnf_set_paste_hook`), `posix_memalign` for `aligned_alloc`, a field named like a C++ keyword is prefixed (`hyper_class`), `expect_word_nocase` only where words are.  `tests/std.sh` compiles 23 grammars and option sets with `gnu99` (implicit declarations are errors) and `g++ -std=gnu++11`.  The two COBOL good files that `cobc` refused for semantics are valid programs now.
- [x] **Bounded islands, `g.rule in $R` (C):** the guest's rule reads the text kept as R, all of it, consuming nothing; errors are at the host's line and column; captures of the sequence or one around it; the other backends refuse it by rule name.  `tests/inside.sh` (18 checks).
- [x] **The code page of the input (C):** `charset "NAME"` in the file a parse starts from (ASCII, UTF-8, ISO-8859-1, UTF-16 and UTF-32 are read by the generated code; any other name through iconv(3)); with none, a byte order mark says (UTF-8, UTF-16, UTF-32), else UTF-8.  Anything but plain UTF-8 is said once on stderr, as a diagnostic.  Every C parser's `parse_text_n` is now this check and the entry that reads UTF-8.  `tests/charset.sh` (16 checks).  A leading byte order mark is skipped by every parser (RFC 8259 §8.1 allows it for JSON; `corpus/json/tests/bad/bom.json` is gone).  Per-rule code pages and switching are deferred (ROADMAP §Phase 1).
