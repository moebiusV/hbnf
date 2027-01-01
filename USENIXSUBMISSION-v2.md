# HyperBNF: Fast, Conforming Systems Parsers from Conceptually Compressed Grammars

*Systems paper (v2). Target: USENIX ATC / LISA (12-page two-column format, excluding references).*

## Abstract

Systems software depends on parsers across every layer — daemon configuration files, data interchange formats, binary wire protocols, and source-code tools — yet almost all production parsers are still written by hand because engineers assume declarative grammars must sacrifice speed, memory, or conformance. This paper presents **HyperBNF**, a unified character-and-octet grammar compiler built on an extended ABNF notation that compiles a single specification to self-contained, zero-copy parsers in C, Rust, Zig, and Ada, with C FFI bindings for dynamic languages and a Tree-sitter target.

HyperBNF removes the fixed lex/yacc boundary so that token definitions, contextual predicates, captures, set-logic clauses, bit-level wire layouts, and SNOBOL4-inspired production rewrites live inside one specification. Where hand-tuned loops still matter, inline `%scan` actions can sit beside a formal grammar twin for differential comparison. Evaluated on OpenBSD's firewall grammar (`pfctl`), HyperBNF parses 100,000 real rules in 113 ms (9.5× faster than OpenBSD's native `parse.y`, in 113.9 MB vs. 149.9 MB RSS) and 1,000,000 rules in 1.10 s (10.0× faster). On 2 MB data-format workloads, generated C parsers reach 922 MB/s on JSON (matching `simdjson`'s 870 MB/s in one-third the RAM), 391 MB/s on TOML 1.0 (7.5× over `tomlc17`), 264 MB/s on YAML 1.2 (5.5× over `libyaml`), and 564 MB/s on XML 1.0 while passing all 34/34 well-formedness checks — exposing several faster-advertised C++ and JavaScript libraries as non-conforming. On C11, a tape layout parses 5.0 MB of Lua, zlib, and SQLite at 40.0 MB/s (vs. 10.4 MB/s for `gcc -fsyntax-only`). Finally, even counting every transitive `include`, uncompressed HyperBNF grammars are 1.94×–6.23× smaller than the `gzip -9`-compressed C parsers they generate (4.55×–21.40× compressed-to-compressed), demonstrating that formal grammars act as conceptual compression rather than macro bloat.

## 1. Introduction

Every Unix daemon ships a parser, and almost all of them follow the same blueprint. OpenBSD's base tree is the cleanest example: more than a dozen daemons — `pfctl`, `bgpd`, `httpd`, `relayd`, `snmpd`, `ldpd`, `unwind`, `ntpd`, and `dhcpleased` — each embed a `parse.y` pairing a hand-written `yylex()` with a Yacc grammar whose actions construct `TAILQ` lists [2, 6]. Those lexers are near-identical clones of `lgetc`, keyword tables, and `strtonum`; the grammars share one top-level skeleton. Across nine daemons, 23,001 lines of `parse.y` contain only 2,160 lines of grammar rules; the remaining 91% is lexer plumbing, keyword tables, and action glue.

The same trade-off dominates the rest of systems parsing. Engineers reach for hand-written C or C++ parsers for JSON, TOML, YAML, XML, wire protocols, and C/COBOL front ends because conventional parser generators impose two penalties. First, the **fixed lex/yacc split** forces global token decisions: when a language treats `1.2.3.4` as an address, `a>b` as a comparison without spaces, or `1.50` as a decimal amount, the lexer grows ad-hoc flags (`allowed_to_end_number` in OpenBSD's lexer is precisely this hack). Second, **runtime abstraction overhead** — separate token arrays, per-token heap duplication, and generic AST nodes — leaves generated parsers an order of magnitude slower and far heavier than hand-tuned loops.

HyperBNF challenges both assumptions. Its core thesis is twofold: **grammars are intelligent compression based on concepts**, and **compiling directly over a unified character-and-octet stream recovers hand-written systems speed without giving up declarative clarity or conformance**. Unlike statistical compressors such as `gzip`, which factor only repeated byte sequences, a grammar factors recursion, precedence, token classes, scope, and repetition. Measuring emitted C parsers *after* `gzip -9` removes mechanical boilerplate shows that even full transitive grammar closures remain 1.94×–6.23× smaller on real languages and daemons (1.06× on indentation-sensitive YAML), and 3.01×–21.40× smaller when both sides are compressed.

This paper is an updated v2 systems evaluation of HyperBNF as it stands at commit `99bc280` (992 commits, 74,788 lines of Ada, 23 language corpora, and 128 test scripts), covering its progression from OpenBSD config parsing to a general systems parser generator and emerging self-rewriting metacompiler. We make four contributions:

1. **A unified character-and-octet grammar notation (§3).** Extending RFC 5234 ABNF [1] (alongside EBNF, BNF, and YBNF input dialects), HyperBNF combines typed subrules, contexts and named scopes, captures (`as K`/`$K`), set-logic (`one`/`all`/`some`/`any of`, `choose`, `permute`, `intersect`), bit-level wire rules (`name@K:N`, `:[expr]`, `?(guard)`, `bitsof`), and SNOBOL4-inspired production rewrites (`=>`, `=>>`, `->`, `->>`) in one notation.
2. **Zero-copy compilation with selectable layouts and verifiable fast paths (§4).** HyperBNF eliminates token arrays, emits tight run-level scanners and first-byte keyword dispatch tables, supports inline `%scan` escape hatches alongside a grammar twin for differential comparison, and targets four output layouts (`ast`, `tape`, `tailq`, `rb`) across C, Rust, Zig, and Ada, plus C FFI and Tree-sitter [12]. Binary rules generate portable shift-and-mask readers and symmetric `--writer` encoders.
3. **Empirical evaluation of speed, conformance, and conceptual compression (§5).** We measure HyperBNF against `byacc+flex`, `bison+flex`, `ANTLR 4`, `tree-sitter`, OpenBSD's native `pfctl` and `ntpd` `parse.y` parsers, mainstream C/C++/Rust/Node/Python libraries for JSON, TOML, YAML, and XML (paired with a 34-case XML 1.0 well-formedness suite), `gcc -fsyntax-only` on 5.0 MB of C11, and `gzip -9`-debloated emitted C parsers.
4. **Production-scale validation and self-rewriting IR foundation (§4.3, §5.4).** We report results on ISO/IEC 1989 COBOL (13× fewer lines than GnuCOBOL's `cobc` rule section, 99.5% agreement), `lispfmt` (a four-dialect Lisp formatter replacing ~24,100 non-test lines of Guile), a C99 pretty-printer preserving unexpanded `#` directives, adoption across six downstream systems projects, and a working S-expression Parser IR (dumping 373 grammars) with initial self-rewriting backend passes.

## 2. Background and Motivation

### 2.1 ABNF and the limits of match-only specs

RFC 5234 ABNF [1] is the grammar notation behind IETF protocol specifications. Its strength for systems work is that it is already character-level: `ALPHA`, `DIGIT`, `HEXDIG`, `SP`, `HTAB`, `CR`, `LF`, and `DQUOTE` are single-character classes, and string literals name sequences of characters rather than pre-lexed tokens. What ABNF omits is everything a parser generator needs to produce usable code: typed values, structured trees, disambiguation rules, context sensitivity, and binary fields. A rule matches or fails, and the specification stops there.

### 2.2 The lex/yacc split: who decides what a word is?

Separating lexical analysis from parsing [2, 3] is a principled design, not an accident. A lexer recognizes a regular language via a finite automaton; a parser recognizes a context-free language via a pushdown automaton. In exchange, the grammar operates over word-sized symbols instead of characters, and the lexer runs in a tight deterministic loop.

Nothing in the input requires that split, however. A character (or octet) is a valid terminal. The real question is *who decides what a word is*. In lex/yacc, the lexer makes one global decision via a fixed word-character set. Every exception — IPv4 addresses containing dots, ratios containing slashes, COBOL words containing hyphens, XML tag names differing from character data, or `a>b` without whitespace — pushes ad-hoc state and special cases back into the lexer.

### 2.3 Anatomy of OpenBSD's `parse.y`

OpenBSD's daemon parsers illustrate both the strength and the cost of the classic pattern [6]:

- **Domain tokens are lexed generically and checked late.** Addresses, MACs, and bounded integers are read as plain strings or numbers and validated inside grammar actions via `inet_pton` or `strtonum`. The lexer's `allowed_to_end_number` flag exists solely to reclassify a digit run as a string when followed by word characters, allowing `1.2.3.4` to survive lexing intact.
- **Native performance is high.** `pfctl` and `ntpd` are fast because their lexers are tight hand-written loops and their grammars are mostly LL(1). Any replacement must preserve that linear-time discipline.
- **Actions fuse parsing with one daemon's memory layout.** `parse.y` actions invoke helpers such as `new_peer()` or `new_filter()` directly during shift/reduce, welding the grammar to one C struct layout. In privsep daemons, the parent subsequently serializes its configuration to unprivileged children over `imsg` using integer identifiers rather than pointers. Separating parsing into a declarative schema producing a typed tree (or streaming into per-statement actions) lets the same grammar serve standalone tools, tests, editors, and FFI callers without losing the daemon's streaming footprint.

## 3. Language and Notation Design

HyperBNF accepts RFC 5234 ABNF alongside EBNF, classic BNF, and YBNF (`parse.y`-style) input dialects. Ordered choice (`|`) resolves alternatives deterministically in declaration order; later alternatives prefixed by an earlier one are rejected. Case sensitivity defaults to literal matching (`%i"..."` per RFC 7405 [23], or file-wide `sensitivity string %i`), comments use `;`, C-style string literals avoid syntactic surprise, and `include` composes shared grammars with local override — a later rule or token definition overrides an earlier one cleanly.

### 3.1 Schema = grammar + types

In HyperBNF, a rule's name carries its type. Consider a compact server block:

```abnf
server    = name listen root redirects aliases tls
name      = str
listen    = "on" iface "port" port
iface     = word
port      = u16
root      = str
redirects = *( "to" dest | "to-group" group )
dest      = str
group     = word
aliases   = 1*alias
alias     = str
tls       = flag
```

Three mechanisms turn this ABNF into a typed parser. First, **named subrules become typed fields**: `server` compiles to a struct/record whose fields match its subrules, literal alternations (`"in" | "out"`) compile to enums, and repetitions (`1*alias`) compile to lists. Second, **built-in scalar rules** (`str`, `word`, `int`, `u8`..`u64`, `i8`..`i64`, `flag`) provide standard representations without leaving the grammar. Third, **quoted literals in a sequence** (`"on"`, `"port"`) match and are discarded, keeping AST structs compact.

For daemon-style configuration loading, a `statements` directive instructs the generated driver to read one statement at a time (ending at a newline outside braces), invoke actions, and free the statement's tree before reading the next. Combined with `macros` and `includes` directives, this provides OpenBSD-style `$macro` expansion and nested `include` files. Syntax errors report multi-line `START..END` spans with line, column, and caret underlining — pointing both at the failing token and at an unclosed opener when relevant.

### 3.2 Character stream, `a>b`, and cross-checked `%scan` actions

HyperBNF's default execution model reads the input buffer directly as a stream of UTF-8 code points, with **no materialized token array**. A bareword is an ordinary grammar rule:

```abnf
bareword   = 1*( ALPHA | DIGIT | "." | "_" | "-" )
comparison = bareword ">" bareword
```

Because `>` is absent from `bareword`, `a>b` parses cleanly without whitespace or global operator tables. Two rules in the same grammar may disagree on word boundaries (`mailaddr` accepts `@`; `bareword` does not). Quoted strings are likewise character-level rules rather than opaque lexer magic.

Matching and interpretation stay strictly decoupled. A run-level scanner matches a span `(kind, len)` directly inside the source buffer and never allocates or examines semantics. Only when a slice must become a typed value does a per-type converter parse the whole contiguous slice once (`strtoull`, `strtod`, boolean lookup, or zero-copy slice reference). Positional constraints such as `where (col ...)` allow indentation- and column-sensitive grammars (e.g., YAML and fixed-format COBOL) without leaving the notation.

Where a hand-written loop outperforms generated matching on a hot token, a grammar may pair a declarative BNF specification with an inline **`%scan` action** in the target language:

```abnf
ipv4 = 1*3DIGIT 3("." 1*3DIGIT)         ; executable spec
ipv4 = %scan { /* tight C loop over (s, pos, len) */ }
```

Because both sit side by side in one file, the test harness cross-checks the scanner action differentially against its grammar twin over a corpus, turning silent lexer drift into an immediate failure. This discipline caught a real bug during IPv6 development: an initial hand-written IPv6 scanner matched any run of hex digits and colons, which happily accepted colon-less tokens and sliced interface names and keywords such as `em0`, `from`, and `beef` at the first hex letter (`e` + `m0`). Comparing the scanner against its one-line formal spec immediately exposed the missing requirement (`colons > 0`) before the parser ever touched a production configuration.

### 3.3 Beyond context-free: contexts, captures, set-logic, and rewrites

Real systems formats and programming languages routinely step outside context-free grammars. Rather than pushing complexity into opaque host-language actions, HyperBNF provides four composable primitives:

- **Captures and backreferences (`as K`, `$K`).** A matched slice binds to `K` and is matched later in the same rule or descendants (`^.rule`). XML uses this to match closing tags against opening tags; COBOL uses `"END-" + $K` to tie scope terminators to their verb without enumerating dozens of redundant rules.
- **Contexts, facts, and named scopes (`in` / `not in`, `%bind`, `%scope`).** Grammars declare symbol sets updated during parsing — modeling C typedef names versus identifiers, lexical scopes, and named namespaces beyond flat LIFO stacks.
- **Set-logic (`one of`, `all of`, `some of`, `any of`, `choose`, `permute`, `intersect`).** Unordered option clauses (common in COBOL data definitions and firewall rules) collapse from factorial alternation trees into single declarative statements.
- **Production rewrites (`=>`, `=>>`, `->`, `->>`).** Inspired by SNOBOL4 [20], rewrites operate over productions rather than arbitrary strings, separating in-place continuation (`=>`), rewind-and-rescan (`=>>`), text rewrites (`->`), and tree rewrites (`->>`). Islands (`include ... as x`) and phase switches (`=> grammar(x)`) allow one grammar to embed another (e.g., preprocessor directives or guest sub-languages).

### 3.4 Unified binary wire layer

Binary protocols follow the same character-stream model with octets and bits as the unit. There is no separate binary mode or file type: a field of *N* bits (`name:N`) makes its enclosing rule a **bit rule**, and text rules and bit rules may coexist and invoke each other in one file. Optional `@K` annotations assert exact bit offsets from the start of the rule, `:[expr]` reads computed octet lengths from previously parsed fields, and `?(guard)` expresses declarative constraints:

```abnf
ipv4 = version@0:4 ihl:4 tos:8 total_length:16
       identification:16 flags:3 frag_offset:13
       ttl:8 protocol:8 header_checksum:16
       src:32 dst:32
       options:[ihl*4 - 20]
       payload:( ?(protocol == 6) t:tcp | ?(protocol == 17) u:udp | rest:*u8 )
```

Because C bitfields have implementation-defined layout and endianness, HyperBNF emits portable big-endian shift-and-mask operations (`vihl >> 4`, `vihl & 0x0F`). A built-in `bitsof(data)` operator bridges text encodings directly into bit rules — enabling, for example, BIP-173/350 Bech32 SegWit decoding [24] in ten readable lines:

```abnf
segwit = words:bitsof(data) version:5 ?(version <= 16)
         program:[(remaining - 30) / 8]
         ?(len(program) >= 2 && len(program) <= 40)
         ?(version != 0 || len(program) == 20 || len(program) == 32)
         pad:bits(align) ?(pad == 0) checksum:30
```

The same grammar compiles with `--writer` to produce symmetric serialization code across C, Rust, Zig, and Ada, rejecting out-of-range field values or inconsistent lengths. Mixed text-and-bit rules (such as `msg = "PKT:" frame ";"`) share one parser position, error record, and arena across both layers; when a text rule resumes at an unaligned bit offset, the generator emits a diagnostic warning rather than silently masking a missing padding field.

## 4. Implementation

### 4.1 Eliminating the allocation storm and selectable layouts

Our earliest generated C parser followed textbook practice: duplicate every token string in the lexer (`lex_dup`) and copy it again into AST fields (`strdup`). On 100,000 synthetic firewall rules (7.68 MB), that produced roughly two million `malloc` calls and peaked at **122 MB RSS** (~1.25 KB/rule).

Three architectural steps cut memory by more than 7×:

1. **Zero-copy token slices and arena allocation (122 MB → 53 MB).** Representing tokens as `(kind, offset, len)` slices and copying surviving strings once into a single arena eliminated per-token and per-field heap calls.
2. **Direct character-stream parsing (53 MB → 17 MB).** Removing the token array altogether eliminated token buffering; generated run-level scanners walk the input buffer in place and materialize only surviving slices, reaching **177 bytes/rule** including rule text.
3. **Compact nodes, streaming, and flat tapes.** Real grammars with wide alternations (such as `pfctl`'s 35-way filter options) bloat naive structs. Compact tagged-union nodes (storing rare struct-valued alternatives by pointer, now the default) cut `pfctl`'s 100k-rule peak RSS from **283.4 MB to 113.9 MB** while speeding parsing from 154 ms to 113 ms (§5.1). For daemon loaders, `statements` streaming frees each statement before reading the next, matching `byacc` at **9.3 MB vs. 9.1 MB** on 100k `ntpd` sensors.

Beyond the default typed tree (`ast`), the C backend offers three additional layouts: **`tape`** (a flat array of 64-bit words requiring only 1.6×–2.1× the input size in RSS, eliminating pointer chasing entirely), **`tailq`** (OpenBSD-idiomatic doubly linked lists), and **`rb`** (red-black trees).

### 4.2 Code-generation optimizations and runtime hygiene

Several compiler passes deliver native-library throughput without hand-tuning individual grammars:

- **Shared-prefix factoring and first-byte dispatch.** Alternatives sharing a leading sequence parse it once; keyword alternations emit byte-indexed dispatch switches rather than cascading `strncmp` chains.
- **Recursion lowering.** Direct left recursion (`xs = xs "," x | x`) and tail right recursion compile directly to tight loops with constant stack depth.
- **Operator-ladder fast path.** A dedicated precedence-ladder pass handles 17-level C-style expressions without deeply nested recursive calls.
- **UTF-8 with ASCII fast path.** Character rules decode UTF-8 code points cleanly, while byte-exact ASCII literals skip decoding entirely on bytes `< 0x80`.
- **Correctness and hardening.** Recent iterations fixed an exponential nesting blowup in the Zig emitter (~3.5×/level on nested expressions), switched C parsing to length-bounded `parse_text_n` so embedded NUL bytes cannot truncate input, enforced word boundaries under `%i` string matching (preventing `ID` from prefix-matching `IDREF`), separated built-in `flag` names from user rules, hardened runtime allocations and string helpers, and ensured generated C compiles cleanly under strict C99, C++, and `-Wall` without bare `-w` suppression.

### 4.3 Compiler architecture today and planned self-rewriting pipeline

The compiler is implemented in Ada (`74,788` lines of `*.adb`/`*.ads`), supporting four native code-generation backends (C, Rust, Zig, Ada), a Tree-sitter grammar emitter, and a C shared-library FFI wrapper exposing `parse_config` and error hooks to Python (`ctypes`), Ruby (`Fiddle`), Perl (`FFI::Platypus`), and newLISP. Templates are currently rendered with a built-in Mustache engine powered by HyperBNF's own generated parser so the compiler carries no external template-library dependency.

Maintaining four monolithic Ada emitters and dozens of templates creates parity drift whenever new notation features arrive. To eliminate that debt, HyperBNF is migrating to a **three-stage plus builder self-rewriting pipeline** driven by its own rewrite operators:

1. **Dialect front ends** (`ebnf`, `abnf`, `ybnf`, `hbnf`) → a compact **~40-operation S-expression Parser IR**. *(Built: the IR dumps 373 repository grammars cleanly.)*
2. **`layouts/` rewrite grammars** transforming the IR for `ast`, `tape`, `tailq`, and `rb`. *(In progress: the `ast` layout rewrite has landed.)*
3. **`languages/` rewrite grammars** transforming laid-out IR into C, Rust, Zig, and Ada source code, retiring the hand-written emitters and Mustache templates. *(In progress: initial self-rewriting passes have landed in `languages/rust`.)*
4. **`builders/` rewrite grammars** and project configuration compiled to object files linked directly into the compiler. *(In progress: `builders/make/` is built; additional build systems are planned.)*

Throughout this paper, all performance and conformance measurements reflect the current C backend; the self-rewriting pipeline is reported strictly according to what is already executing versus planned.

## 5. Evaluation

**Experimental setup.** Benchmarks ran on a 6-core/12-thread AMD Ryzen 5 7600 running Debian (glibc 2.41), compiled with GCC 14.2.0 at `-O2` (same flags across native C/C++ libraries), one process per run, reporting wall-clock parse time and `getrusage` peak RSS. Baselines include `byacc` 20241231, `bison` 3.8.2, `flex` 2.6.4, `tree-sitter` 0.27.1, `ANTLR` 4.13.2 (JVM 21), `expat` 2.9.0, `libxml2` 2.12.7, `pugixml` 1.14, `TinyXML-2` 11.0.0, `RapidXML` 1.13, `serde_json` 1.0.154, `toml` (Rust) 0.9.12, Node 20.19.2, and Python 3.13.5.

*Load conditions (threats noted in §6).* Parser-generator and OpenBSD daemon runs (`pfctl`, `ntpd`, synthetic rules) executed at host load average 3.27 (best of up to 5 runs). Data-format library comparisons executed on a busier host (load average 9, best of up to 9 runs) where page-fault overhead inflated allocating runs; quiet-machine reference probes recorded `simdjson` at 1.7 ms (vs. 2.3 ms under load), `rapidyaml` 15–18 ms (vs. 21 ms), `RapidJSON` 5.0 ms (vs. 5.1 ms), `tomlc17` 36–38 ms (vs. 38 ms), `libyaml` 37–41 ms (vs. 42 ms), and HyperBNF's own JSON tree 1.9 ms (vs. 2.8 ms) and YAML tree 8.5 ms (vs. 12 ms). No number in Tables 1–2 has been adjusted.

### 5.1 Configuration and firewall rulesets

Table 1 compares HyperBNF against classic parser generators on synthetic five-field `pf`-style rules (77 B/rule, e.g., `pass in on em0 proto tcp from 192.168.3.7 port 51234 to 192.168.9.1 port 443`) and against OpenBSD's native `parse.y` grammars on real `pfctl` rules (91 B/rule) and `ntpd` sensor configurations.

| Workload | Parser | Time | Throughput | Peak RSS |
|---|---|---:|---:|---:|
| Toy `pf`, 100k (7.68 MB) | **HyperBNF C** | **15 ms** | **526 MB/s (6.8M/s)** | **17 MB** |
| Toy `pf`, 100k (7.68 MB) | `byacc` + `flex` | 52 ms | 3.5× slower | 29 MB |
| Toy `pf`, 100k (7.68 MB) | `bison` + `flex` | 53 ms | 3.5× slower | — |
| Toy `pf`, 100k (7.68 MB) | `ANTLR 4` (warm / cold) | 95 / 301 ms | 6.3× / 20× slower | 217–471 MB |
| Toy `pf`, 100k (7.68 MB) | `tree-sitter` | 213 ms | 14× slower | 58 MB |
| Toy `pf`, 1M (76.86 MB) | **HyperBNF C** | **148 ms** | **520 MB/s (6.8M/s)** | **137 MB** |
| Toy `pf`, 1M (76.86 MB) | `byacc` + `flex` | 523 ms | 3.5× slower | 273 MB |
| Toy `pf`, 1M (76.86 MB) | `tree-sitter` | 2,164 ms | 14.6× slower | 564 MB |
| Real `pfctl`, 100k (9.18 MB) | **HyperBNF C (compact)** | **113 ms** | **81 MB/s (886K/s)** | **113.9 MB** |
| Real `pfctl`, 100k (9.18 MB) | HyperBNF C (`--no-compact`) | 154 ms | 60 MB/s (649K/s) | 283.4 MB |
| Real `pfctl`, 100k (9.18 MB) | OpenBSD `pfctl` `parse.y` | 1.08 s | 9 MB/s (93K/s) | 149.9 MB |
| Real `pfctl`, 1M (91.86 MB) | **HyperBNF C (compact)** | **1.10 s** | **84 MB/s (909K/s)** | **1,123.3 MB** |
| Real `pfctl`, 1M (91.86 MB) | OpenBSD `pfctl` `parse.y` | 11.00 s | 8 MB/s (91K/s) | 1,481.9 MB |
| Real `ntpd`, 100k (6.14 MB) | HyperBNF C (bound) | 79 ms | 78 MB/s (1,272K/s) | 9.3 MB |
| Real `ntpd`, 100k (6.14 MB) | OpenBSD `ntpd` `parse.y` | 55 ms | 111 MB/s (1,810K/s) | 9.1 MB |
| Real `ntpd`, 1M (62.39 MB) | HyperBNF C (bound) | 790 ms | 79 MB/s (1,266K/s) | 77.9 MB |
| Real `ntpd`, 1M (62.39 MB) | OpenBSD `ntpd` `parse.y` | 572 ms | 109 MB/s (1,747K/s) | 77.8 MB |

*Table 1. Configuration and firewall parser throughput and peak RSS. Throughput scales linearly from 100k to 1M rules across every workload. Tree-sitter's incremental re-parse after a single-byte edit on the 100k toy ruleset remained 2.1× slower than HyperBNF's cold parse.*

Three results stand out. First, on the synthetic ruleset, HyperBNF runs **3.5× faster than `byacc+flex` and `bison+flex`**, **6.3×–20× faster than `ANTLR 4`**, and **14× faster than `tree-sitter`** at a fraction of their RAM. Second, on **real OpenBSD `pfctl` syntax**, the compact generated parser beats OpenBSD's hand-written `parse.y` by **9.5× at 100k rules (113 ms vs. 1.08 s)** and **10.0× at 1M rules (1.10 s vs. 11.00 s)** while consuming **24% less memory** (`113.9 MB` vs. `149.9 MB`; `1.12 GB` vs. `1.48 GB`). Third, on the fully bound `ntpd` daemon (which runs identical daemon actions and frees each statement immediately), peak RSS matches `byacc` (`9.3 MB` vs. `9.1 MB`) within 1.4× of native `parse.y`'s speed.

Across all nine OpenBSD daemons (`bgpd`, `dhcpleased`, `httpd`, `ldpd`, `ntpd`, `pfctl`, `relayd`, `snmpd`, `unwind`), native `parse.y` sources total **23,001 lines** — 10,785 lines of lexer/keyword/C boilerplate, 10,056 lines of semantic actions, and 2,160 lines of grammar rules. HyperBNF expresses all nine grammars in **1,877 lines** plus a shared 30-line `obconf.hbnf`. Counting complete bound implementations (grammar plus daemon action glue), **`ntpd` drops from 731 → 353 lines (−52%)** and **`unwind` from 831 → 331 lines (−60%)**.

### 5.2 Data formats, XML conformance, and C11

Table 2 compares generated C parsers against widely deployed hand-written libraries on 2 MB inputs for JSON, TOML 1.0, YAML 1.2, and XML 1.0, plus 47 preprocessed C11 translation units (5.0 MB total from Lua 5.4.7, zlib 1.3.1, and the SQLite 3.45.1 amalgamation).

| Format (size) | Tool | Time | MB/s | Peak RSS | XML WFC |
|---|---|---:|---:|---:|---:|
| JSON (2.00 MB) | **HyperBNF C (`%emit tape`)** | **2.2 ms** | **922** | **4 MB (1.6×)** | — |
| JSON (2.00 MB) | `simdjson` (DOM) | 2.3 ms | 870 | 12 MB (5.6×) | — |
| JSON (2.00 MB) | **HyperBNF C (tree)** | **2.8 ms** | **727** | **7 MB (2.7×)** | — |
| JSON (2.00 MB) | `RapidJSON` / `serde_json` | 5.1 / 14 ms | 393 / 145 | 9 / 20 MB | — |
| JSON (2.00 MB) | `Node JSON.parse` / `cJSON` / `Python json` | 9.6 / 12 / 12 ms | 207 / 166 / 170 | 54 / 17 / 20 MB | — |
| TOML 1.0 (1.99 MB) | **HyperBNF C (`%emit tape`)** | **5.1 ms** | **391** | **5 MB (2.0×)** | — |
| TOML 1.0 (1.99 MB) | **HyperBNF C (tree)** | **5.8 ms** | **345** | **10 MB (4.3×)** | — |
| TOML 1.0 (1.99 MB) | `tomlc17` / `toml++` / `toml` (Rust) | 38 / 45 / 59 ms | 52 / 44 / 34 | 17 / 26 / 57 MB | — |
| TOML 1.0 (1.99 MB) | `Python tomllib` / `toml11` | 255 / 650 ms | 8 / 3 | 26 / 93 MB | — |
| YAML 1.2 (1.99 MB) | **HyperBNF C (`%emit tape`)** | **7.5 ms** | **264** | **5 MB (1.7×)** | — |
| YAML 1.2 (1.99 MB) | **HyperBNF C (tree)** | **12 ms** | **160** | **18 MB (8.9×)** | — |
| YAML 1.2 (1.99 MB) | `rapidyaml` / `libyaml` / `libfyaml` | 21 / 42 / 69 ms | 93 / 48 / 29 | 25 / 39 / 84 MB | — |
| YAML 1.2 (1.99 MB) | `yaml-cpp` / `PyYAML` | 287 / 709 ms | 7 / 3 | 110 / 118 MB | — |
| XML 1.0 (2.00 MB) | `pugixml` (DOM, in place) | 2.8 ms | 719 | 10 MB | 8/34 ✗ |
| XML 1.0 (2.00 MB) | **HyperBNF C (tape)** | **3.5 ms** | **564** | **5 MB (2.1×)** | **34/34** |
| XML 1.0 (2.00 MB) | `RapidXML` (DOM, in place) | 3.9 ms | 515 | 13 MB | 7/34 ✗ |
| XML 1.0 (2.00 MB) | **HyperBNF C (tree)** | **4.3 ms** | **462** | **10 MB (4.5×)** | **34/34** |
| XML 1.0 (2.00 MB) | `libxml2` SAX2 / `expat` events | 4.8 / 8.4 ms | 415 / 238 | 6 / 5 MB | 34/34 |
| XML 1.0 (2.00 MB) | `TinyXML-2` / `fast-xml-parser` | 10 / 271 ms | 196 / 7 | 17 / 113 MB | 9/34 ✗ / 0/34 ✗ |
| C11 (5.0 MB, 47 TUs) | **HyperBNF C (`--layout=tape`)** | **0.12 s** | **40.0** | **27 MB** | — |
| C11 (5.0 MB, 47 TUs) | **HyperBNF C (tree)** | **0.20 s** | **24.4** | **47 MB** | — |
| C11 (5.0 MB, 47 TUs) | `gcc -fsyntax-only` | 0.48 s | 10.4 | — | — |

*Table 2. Format-library and C11 comparison (load average 9 for format libraries; see text and §6 for quiet-machine reference deltas and caveats). XML WFC counts how many of 34 ill-formed XML 1.0 documents each parser properly rejects. C11 peak RSS is measured on the largest single unit (2.5 MB SQLite amalgamation); `gcc -fsyntax-only` also performs type checking and launches one process per translation unit.*

HyperBNF's tape layout reaches **922 MB/s on JSON** (matching `simdjson` DOM [10] at **870 MB/s** using **4 MB vs. 12 MB RSS** — note `simdjson` is 1.7 ms on a quiet host, while HyperBNF's tree dropped from 2.8 ms to 1.9 ms), **7.5× over `tomlc17`** on TOML 1.0, **5.5× over `libyaml`** (and 2.8× over `rapidyaml`) on YAML 1.2, and **3.8× over `gcc -fsyntax-only`** on 5.0 MB of C11.

The XML 1.0 row reveals an important systems lesson about **speed vs. conformance**. On raw time, `pugixml` (2.8 ms) and `RapidXML` (3.9 ms) appear competitive — until tested against 34 documents each violating one XML 1.0 well-formedness constraint [27] (forbidden control bytes, invalid UTF-8, stray `]]>` or `<`, duplicate attributes, malformed character references, undeclared entities). **`pugixml` rejects only 8/34, `RapidXML` 7/34, `TinyXML-2` 9/34, and `fast-xml-parser`'s `parse` 0/34.** Against **conforming** parsers (`libxml2` [29] SAX2 at 415 MB/s and `expat` [30] at 238 MB/s, both 34/34), HyperBNF's grammar-generated tape parser is **the fastest conforming parser at 564 MB/s** (tree: 462 MB/s), subject to the concrete-syntax caveat in §6.

### 5.3 Conceptual compression: beating `gzip -9` and LLM token budgets

A skeptic seeing raw grammar expansion ratios (11×–77× more C than grammar) rightly asks: *is the emitted C simply verbose boilerplate?* To test this, we compress the emitted C parser with **`gzip -9`** (LZ77 + Huffman), stripping every byte of repetitive templates, branch patterns, and boilerplate down to its statistical floor. If a grammar merely expanded macros, `gzip -9` would shrink the C parser below the grammar.

Table 3 reports the exact byte counts measured at commit `99bc280` across ten grammars, counting the **entire transitive `include` closure** of each grammar (including shared `common.hbnf`, `ascii.hbnf`, token grammars, and reserved-word lists).

| Grammar | Single file | Full closure (files) | Closure `gzip -9` | Emitted C | Emitted C `gzip -9` | **`C.gz / closure`** | **`C.gz / g.gz`** |
|---|---:|---:|---:|---:|---:|---:|---:|
| `json.hbnf` | 702 B | 4,202 B (4) | 1,928 B | 72,704 B | 14,375 B | **3.42×** | **7.46×** |
| `toml.hbnf` | 561 B | 5,799 B (4) | 2,402 B | 192,485 B | 21,795 B | **3.76×** | **9.07×** |
| `yaml.hbnf` | 5,379 B | 10,650 B (4) | 3,744 B | 683,746 B | 57,201 B | **5.37×** | **15.28×** |
| `c11.hbnf` | 10,471 B | 28,108 B (4) | 7,183 B | 960,343 B | 80,622 B | **2.87×** | **11.22×** |
| `gnu99.hbnf` | 11,519 B | 17,885 B (4) | 5,539 B | 1,151,175 B | 90,578 B | **5.06×** | **16.35×** |
| `algol60.hbnf` | 6,532 B | 8,968 B (3) | 3,353 B | 335,717 B | 36,341 B | **4.05×** | **10.84×** |
| `cobol.hbnf` | 38,335 B | 51,053 B (5) | 14,862 B | 3,949,829 B | 318,027 B | **6.23×** | **21.40×** |
| `obconf_ntpd.hbnf` | 2,392 B | 9,226 B (4) | 3,931 B | 101,475 B | 17,869 B | **1.94×** | **4.55×** |
| `obconf_httpd.hbnf` | 8,802 B | 15,636 B (4) | 5,491 B | 315,643 B | 39,317 B | **2.51×** | **7.16×** |
| `obconf_pfctl.hbnf` | 24,098 B | 30,932 B (4) | 9,410 B | 676,787 B | 72,190 B | **2.33×** | **7.67×** |

*Table 3. Full-closure conceptual compression at commit `99bc280` (`--backend=c`, `gzip` level 9). Even uncompressed full grammar closures beat maximally gzipped emitted C on all ten specifications.*

Every grammar — **uncompressed**, carrying every shared helper file — is smaller than the `gzip -9` C parser it generates, from **1.94×–2.51×** on OpenBSD daemons and **5.37×** on indentation-heavy YAML to **5.06×** on GNU99 and **6.23×** on COBOL (a 51 KB closure expanding to 3.95 MB of C that cannot compress below 318 KB). Comparing `gzip -9` to `gzip -9`, grammars achieve **4.55× to 21.40×** compression. (For reference, single-file `json.hbnf` is 702 B vs. 14,375 B `C.gz`, and `toml.hbnf` is 561 B vs. 21,795 B `C.gz`, though Table 3 uses the stricter full-closure metric.)

The same conceptual compression reduces **LLM tokenizer costs** (`o200k_base`) relative to standard reference grammars: ALGOL 60 drops **61%** (2,290 → 890 tokens, 56% fewer rules), GCC 4.0.4 C drops **64%** (6,050 → 2,149, 53% fewer rules), YAML 1.2 drops **46%** (4,927 → 2,642, 53% fewer rules), JSON drops **35%** (379 → 247, 43% fewer rules), and TOML 1.0 drops **28%** (1,564 → 1,130, 64% fewer rules). Because constrained decoding lifts structured tool-call accuracy from 92% to 100% in production serving [28], a single HyperBNF grammar can serve both as a native parser and as a compact decoder constraint.

### 5.4 Language-scale and production case studies

Table 4 summarizes HyperBNF beyond microbenchmarks, showing that the same notation scales to complex legacy languages, real developer tools, binary protocols, and downstream systems repositories.

| Case study | Scale / baseline | Observed result |
|---|---|---|
| **COBOL core** (ISO/IEC 1989 [25]) | 3 files: 242 rules, 430 lines, 5,477 symbols, 35,534 chars vs. GnuCOBOL `cobc` `parser.y` rules-only [26] (1,296 rules, 5,598 lines, 10,059 symbols, 87,271 chars) | **5.4× fewer rules, 13× fewer lines**, 1.8× fewer symbols, 2.5× fewer chars; **99.5% agreement** (1,113/1,118 GnuCOBOL, 218/219 NIST without `COPY`/`REPLACE`) |
| **`lispfmt`** (production formatter) | Rewrites `sift` (~24,100 non-test LOC of Guile) across Scheme, Racket, Emacs Lisp, and Common Lisp | Full CLI, YAML config, LSP integration, and in-memory gzip `.el.gz` decompression |
| **C99 round-trip formatter** | Preprocessor-laden C99 source files | Round-trips C99 while preserving unexpanded `#` preprocessor directives intact |
| **Binary wire & mixed rules** | Ethernet, ARP, IPv4, IPv6, TCP, UDP; BIP-173/350 SegWit (`bitsof`) | Validated read and `--writer` byte fixtures across C, Rust, Zig, and Ada |
| **Downstream adoption** | 6 downstream systems codebases | Used for filesystem tools/scripts (`filsys`), 9P serving (`9share`), windowing (`wincan`), ISA specs (`pdp64`), and media pipelines (`biblevoice`, `yt-transcribe`) |

*Table 4. Language-scale and production case studies demonstrating HyperBNF outside synthetic benchmarks.*

## 6. Limitations, Threats to Validity, and Planned Work

**Benchmark environment and XML entity decoding.** The format-library runs in Table 2 occurred at host load average 9, inflating allocating runs more than static baselines; camera-ready numbers require a quiet, CPU-pinned rerun reporting medians and spread alongside best-of-N. In addition, HyperBNF's timed XML, TOML, YAML, and C11 runs build concrete syntax rather than full semantic models (XML entity references remain nodes rather than decoded text, TOML/YAML omit semantic table/duplicate-key validation, and C11 omits type-checking). End-to-end semantic parity must be timed identically on a quiet host to close that gap completely. Subsequent work also added `skalibs`-backed overflow-checked C allocation helpers, SSE2 acceleration paths, and indirect left-recursion inlining (up to 8 steps).

**Host-language escapes and remaining bindings.** Not every grammar in the repository is purely declarative yet: the C preprocessor grammar (`cpp.hbnf`) still embeds substantial raw C logic (~85% of lines) that belongs in native rewrite passes, and while `ntpd` and `unwind` have full OpenBSD daemon action bindings, `pfctl` is measured building HyperBNF's compact tree rather than `struct pf_rule`.

**Planned compiler and language extensions.** Five capabilities remain on the roadmap rather than in the evaluated artifact: (1) **Generalized ambiguity / GLR parsing** ("pay only for what you use"), required for C++23 declarators and the Most Vexing Parse; (2) **non-C parity for bounded islands** (`guest.rule in $R`, built in C) and **Switch Phase 2** (token/scalar overrides with host return) for COBOL `>>SOURCE FORMAT`, `EXEC SQL`, and delayed C++ class-body parsing; (3) **completing the self-rewriting pipeline** (§4.3) to retire all monolithic Ada emitters and Mustache templates across C, Rust, Zig, and Ada; (4) **opt-in error recovery** modeled on Common Lisp restarts; and (5) a **constrained-decoding grammar emitter** for LLM serving stacks [28].

## 7. Related Work

**Classic parser and scanner generators.** Yacc [2], Bison, and Lex/Flex [3] remain the systems baseline; HyperBNF keeps their readability and linear-time discipline while eliminating the global lexer boundary and matching or outperforming `byacc+flex` by 3.5× on synthetic rules and `pfctl`'s native `parse.y` by 9.5×–10×. High-speed DFA generators such as `re2c` [13] and Ragel [14] compile regular expressions to tight loops but stop short of recursive grammars and typed trees. ANTLR 4 [11] brings powerful adaptive LL(*) parsing and rich tooling at substantially higher runtime and memory cost (6.3×–20× slower, 217–471 MB RSS on 100k rules).

**PEGs, scannerless parsing, and incremental parsers.** Ford's PEGs [4] remove the lexer split via ordered choice over characters, which HyperBNF adopts, while avoiding unconstrained packrat/backtracking overhead through shared-prefix factoring, first-byte dispatch, and loop lowering for direct left recursion. Visser's SGLR [5] and Stratego/XT [21] pioneered scannerless parsing coupled to tree transformation; HyperBNF brings a similar philosophy to lightweight, zero-dependency, single-file systems parsers with explicit bit-level wire rules. Tree-sitter [12] optimizes for continual editor re-parsing; for parse-once systems workloads, HyperBNF is 14× faster cold and 2.1× faster than Tree-sitter's incremental single-byte edit on 100k rules, while also emitting Tree-sitter grammars when editor integration is needed.

**Binary and data-description languages.** Nail [7] introduced bidirectional grammar-driven packet parsing and serialization with dependent length fields and explicit transformations; EverParse [8] delivers formally verified zero-copy parsers for authenticated message formats; DaeDaLus [31] compiles typed, parameterized, bit-accurate parsers with non-contiguous stream combinators to C++ and Haskell; PADS [9] generates parsers and tools for ad-hoc log formats; Hammer [15] and Nom [16] provide binary parser combinators in C and Rust. HyperBNF shares Nail's bidirectional vision (`--writer`) and differs by unifying **both** text/configuration/programming languages and bit-level binary rules in one grammar notation with shared AST, arena, and error state.

**Hand-tuned format libraries.** `simdjson` [10] exploits SIMD bitmasking for gigabyte-per-second JSON parsing; `libxml2` [29] and `expat` [30] set the conformance bar for XML 1.0. HyperBNF shows that a general grammar compiler emitting scalar portable C with a flat tape layout can operate in the same throughput tier as `simdjson` (with 3× smaller RSS) while surpassing conforming XML libraries and exposing non-conforming shortcuts in faster-advertised parsers.

**Metacompilers and formal roots.** Schorre's META II [17] demonstrated compact self-describing syntax-directed compilers decades ago. HyperBNF draws its parameterized hyper-rules from van Wijngaarden's W-grammars [18], its rule-level predicates from Definite Clause Grammars [19], its production-rewrite mindset from SNOBOL4 [20], and its insistence on compact conceptual notations from Backus's critique of ad-hoc language design [22].

## 8. Conclusion

Systems engineers have long treated declarative grammars and hand-written native parsers as opposites: grammars for specs, C loops for production. HyperBNF demonstrates that the trade-off is an artifact of the fixed lex/yacc split and allocation-heavy AST codegen, not of grammars themselves. By compiling unified character-and-octet specifications directly to zero-copy run-level scanners, compact nodes, and flat tapes — while retaining formal-spec-checked `%scan` escape hatches — a single grammar beats `byacc+flex` by 3.5×, beats OpenBSD's `pfctl` `parse.y` by 9.5×–10× in less memory, rivals `simdjson` and outpaces `tomlc17`, `libyaml`, and conforming XML parsers, and compresses COBOL to 13× fewer lines than `cobc`. Best of all, even after `gzip -9` strips boilerplate from the emitted C, every tested grammar closure remains smaller than the compressed parser it produces — empirical evidence that formal grammars are intelligent compression based on concepts.

## References

[1] D. Crocker and P. Overell, "Augmented BNF for Syntax Specifications: ABNF," RFC 5234, 2008.
[2] S. C. Johnson, "Yacc: Yet Another Compiler-Compiler," Bell Labs CSTR 32, 1975.
[3] M. E. Lesk and E. Schmidt, "Lex — A Lexical Analyzer Generator," Bell Labs CSTR 39, 1975.
[4] B. Ford, "Parsing Expression Grammars: A Recognition-Based Syntactic Foundation," *Proc. ACM POPL*, 2004.
[5] E. Visser, "Scannerless Generalized-LR Parsing," Technical Report P9707, University of Amsterdam, 1997.
[6] OpenBSD Project, `usr.sbin/httpd/parse.y`, `sbin/pfctl/parse.y`, and related daemon parsers, https://cvsweb.openbsd.org.
[7] J. Bangert and N. Zeldovich, "Nail: A Practical Tool for Parsing and Generating Data Formats," *Proc. USENIX OSDI*, 2014.
[8] T. Ramananandro, A. Delignat-Lavaud, C. Fournet, N. Swamy, T. Chajed, N. Kobeissi, and J. Protzenko, "EverParse: Verified Secure Zero-Copy Parsers for Authenticated Message Formats," *Proc. USENIX Security*, 2019.
[9] K. Fisher and R. Gruber, "PADS: A Domain-Specific Language for Processing Ad Hoc Data," *Proc. ACM PLDI*, 2005.
[10] G. Langdale and D. Lemire, "Parsing Gigabytes of JSON per Second," *VLDB Journal*, 28(6), 2019.
[11] T. Parr, S. Harwell, and K. Fisher, "Adaptive LL(*) Parsing: The Power of Dynamic Analysis," *Proc. ACM OOPSLA*, 2014.
[12] M. Brunsfeld et al., "Tree-sitter: An Incremental Parsing System for Programming Tools," https://tree-sitter.github.io.
[13] P. Bumbulis and D. D. Cowan, "RE2C: A More Versatile Scanner Generator," *ACM LOPLAS*, 2(1–4), 1993.
[14] A. Thurston, "Parsing Computer Languages with an Automaton Compiled from a Single Regular Expression," *Proc. CIAA*, 2006.
[15] M. Patterson, "Hammer: A Parser Combinator Library for Binary Formats in C," https://github.com/UpstandingHackers/hammer.
[16] G. Couprie, "Nom: A Byte-Oriented, Zero-Copy Parser Combinators Library in Rust," https://github.com/rust-bakery/nom.
[17] D. V. Schorre, "META II: A Syntax-Oriented Compiler Writing Language," *Proc. ACM National Conference*, 1964.
[18] A. van Wijngaarden et al., "Revised Report on the Algorithmic Language ALGOL 68," *Acta Informatica*, 5(1–3), 1975.
[19] F. C. N. Pereira and D. H. D. Warren, "Definite Clause Grammars for Language Analysis," *Artificial Intelligence*, 13(3), 1980.
[20] R. E. Griswold, J. F. Poage, and I. P. Polonsky, *The SNOBOL4 Programming Language*, 2nd ed., Prentice-Hall, 1971.
[21] M. Bravenboer, K. T. Kalleberg, R. Vermaas, and E. Visser, "Stratego/XT 0.17: A Language and Toolset for Program Transformation," *Science of Computer Programming*, 72(1–2), 2008.
[22] J. Backus, "Can Programming Be Liberated from the von Neumann Style? A Functional Style and Its Algebra of Programs," *Communications of the ACM*, 21(8), 1978.
[23] P. Kyzivat, "Case-Sensitive String Support in ABNF," RFC 7405, 2014.
[24] P. Wuille and G. Maxwell, "Base32 Address Format for Native v0–16 Witness Outputs (Bech32)," BIP-173, 2017; P. Wuille, "Bech32m Format for v1+ Witness Addresses," BIP-350, 2020.
[25] ISO/IEC 1989:2014 / 2023, *Information Technology — Programming Languages, Their Environments and System Software Interfaces — Programming Language COBOL*.
[26] GnuCOBOL Project, `cobc/parser.y`, https://gnucobol.sourceforge.io.
[27] W3C, *Extensible Markup Language (XML) 1.0 (Fifth Edition)*, 2008.
[28] D. Donkervliet and J. Li, "Constrained Decoding for Reliable Tool Calling," Ubicloud Engineering Report, 2026.
[29] D. Veillard et al., "libxml2: The XML C Parser and Toolkit of GNOME," https://gitlab.gnome.org/GNOME/libxml2.
[30] J. Clark et al., "Expat: A Stream-Oriented XML Parser Library," https://libexpat.github.io.
[31] I. Diatchki et al., "DaeDaLus: Safer Document Parsing," *Proc. ACM PLDI*, 2024, doi:10.1145/3656410.
