<!-- {% raw %} -->
# How HyperBNF came to be

[← overview](README.md) · [precursor survey (METAHISTORY.md)](METAHISTORY.md)

This is the history of HyperBNF told through its ideas: what each one is, when it came in, why, what happened to it, and where it stands. It is separate from [`METAHISTORY.md`](METAHISTORY.md), which surveys parser generators and metacompilers from 1943 to 2014. The decisions themselves are in `decision-register.md`, `decisions-and-status.md`, `obconf.md`, `WHY.md`, and `ROADMAP.md`, which govern where this page disagrees with them.

**How to read it.** Quotations are mine, copied as typed, spelling slips included, unless another speaker is named. Times of day are left out and dates are UTC (the universal clock, so an evening here can carry the next day's date). "The assistant" is whichever AI I was talking to. Where a reason is written down it is given; where I have had to infer one it says *inferred*; where there is none it says "no reason recorded".

## In one page

**Where I started.** Inside an Ada trading harness, on 2026-09-19, wanting a parser for OpenBSD-style server configuration files (`httpd.conf`, `pf.conf` — "somewhere between C and tcl") broken out "as a standalone bit of kit that noone will suspect comes from the harness".

**Where I am.** At `99bc280` (992 commits, 2026-12-27; documentation commit `234c5ab` adds this page, renames `HISTORY.md` to `METAHISTORY.md`, updates `USENIXSUBMISSION.md`, and adds `USENIXSUBMISSION-v2.md`): 74,788 lines of Ada (`*.adb`/`*.ads`), 23 language corpora, 128 test scripts, five back ends (C, Rust, Zig, Ada, Tree-sitter), four output layouts (`ast`, `tape`, `tailq`, `rb`), bit-level wire rules, contexts and named scopes, set-logic, production rewrites (`=>`, `=>>`, `->`, `->>`), an S-expression Parser IR that dumps 373 grammars, initial self-rewriting passes in `languages/rust`, and use inside six other projects (`filsys`, `9share`, `wincan`, `pdp64`, `biblevoice`, `yt-transcribe`).

**What I keep circling.** The name and scope; keeping the grammar as the source of truth against raw host-code blocks; speed against conformance and readability; flat syntax against context-sensitive languages; Mustache templates against rewrite grammars over IR; and C-first drift against parity across all four native back ends. The [last two sections](#what-i-have-circled-around) list these.

**The stages.**

| Dates | Stage | The question of the day |
|---|---|---|
| 2026-09-19 to 09-21 | [The roots, the name, and the first two days](#1-the-roots-the-name-and-the-first-two-days) | Can one grammar replace OpenBSD's `parse.y` files? |
| 2026-09-22 to 10-05 | [Against yacc, and what gzip showed](#2-against-yacc-and-what-gzip-showed) | How fast and how small is a generated parser? |
| 2026-10-06 to 10-31 | [Wire protocols, real libraries, and token counts](#3-wire-protocols-real-libraries-and-token-counts) | Can one notation cover binary protocols, data formats, and C? |
| 2026-10-31 to 11-14 | [Contexts, COBOL, rewrites, and the pipeline](#4-contexts-cobol-rewrites-and-the-pipeline) | What does it take to read COBOL, C preprocessing, and itself? |
| 2026-11-28 to 12-10 | [The audits](#5-the-audits) | Is what I was told true? |
| 2026-12-10 to 12-27 | [December: `lispfmt`, the IR, and the audit fixes](#6-december-lispfmt-the-ir-and-the-audit-fixes) | Does the rewrite architecture hold on real software? |

## 1. The roots, the name, and the first two days

### An OpenBSD config parser outside the harness

OpenBSD's network daemons (`pfctl`, `bgpd`, `httpd`, `relayd`, `ntpd`, and others) share one configuration style. Each daemon implements it separately with a Yacc grammar (`parse.y`) plus a hand-written C lexer, keyword table, and action glue.

* **Brought in.** 2026-09-19, commit `2b65b61`: `Add hbnf: OpenBSD-style (parse.y) config parser crate`, started inside an Ada trading harness as the `C1 config grammar`.
* **Why.** "openbsd uses this configuration style over and over it's a bit like tcl actually, somewhere between C and tcl". I wanted it separated: "be cool for you to make this parser into an aport also, as a standalone bit of kit that noone will suspect comes from the harness".
* **Standing**, outgrown as a config-only parser.

### The name

Several names were tried on 2026-09-20 before the acronym settled.

* Rejected `openbsd-config` ("openbsd-config sounds like a boot utility; we need something more appropriate") and `pf-grammar`. Tried `rede`, then `hbconf`.
* The same day: "it being  a grammar rather than a library is a key point". That led to **"hartmaier-brauer normal form"**, then `libhbnf`, then:
  > "hbnf now stands for hartmeier brauer norby floter instead of normal form"

  The initials name four authors of OpenBSD `parse.y` grammars: Daniel **H**artmeier (`pf.conf`, 2001), Henning **B**rauer (`bgpd`, 2002), Esben **N**orby (`ospfd`, 2004), and Reyk **F**loeter (`hoststated`/`relayd`, 2007). Surname initials like FNV, with the last three letters spelling BNF.
* **`astbnf`.** Coined the same day (`2ee4317`, `R4`) for the general ABNF-based AST-to-code generator. Folded back into `hbnf` within 24 hours (`a3403dd`, `32c49f0`, `R16`, `R40`, `R44`):
  > "hbnf is the only thing that has ever existed"
* **`HyperBNF` and `obconf`.** On 2026-10-07 (`R280`): "HBNF can be Hyper BNF", after van Wijngaarden's two-level hyper-rules. On 2026-10-08 (`R287`): "also it is obconf not oconf (the OpenBSD server configuration style)". `HyperBNF` names the metacompiler; `obconf` names the OpenBSD config style.
* **Standing.**

### Four back ends and nine daemons

Within 48 hours of `2b65b61`:

* Four code generators emitted parsers from one grammar: C, Rust, Zig, and Ada.
* Nine OpenBSD daemon grammars were drafted: `pfctl`, `bgpd`, `httpd`, `relayd`, `snmpd`, `ldpd`, `unwind`, `ntpd`, and `dhcpleased`.
* Running the grammar against real configs exposed an IPv6 scanner bug: accepting hex digits and colons indiscriminately matched colon-less tokens and split `em0`, `from`, and `beef` at the leading hex letter. Requiring a colon (`colons > 0`) fixed it against the one-line BNF twin.
* The first draft of `USENIXSUBMISSION.md` was written to record the design and measurements.

## 2. Against yacc, and what gzip showed

### Nine `parse.y` files

Across the nine OpenBSD daemons (`bench/results/parsey.md`), the native `parse.y` files total 23,001 lines: 10,785 lines of lexer, keyword tables, and C helpers; 10,056 lines of semantic actions; and 2,160 lines of grammar rules.

The nine HyperBNF grammars total 1,877 lines plus a shared 30-line `obconf.hbnf`. Where the daemon's C action glue is bound directly to the parser, whole files drop from 731 to 353 lines on `ntpd` (52% saved) and from 831 to 331 lines on `unwind` (60% saved). Byte-identity tests compare the generated parsers against the native `parse.y` outputs.

### Speed and the allocation storm

A parser generator that duplicates every token string in a lexer and again into AST nodes allocates heavily. On 100,000 synthetic five-field `pf`-style rules (7.68 MB), the first C generator peaked at 122 MB RSS (roughly 1.25 KB per rule).

* Zero-copy `(kind, offset, len)` slices plus a single string arena cut peak RSS to 53 MB.
* Removing the token array and scanning the input buffer in place cut peak RSS to 17 MB (177 bytes per rule, rule text included).
* Compact tagged-union nodes (storing rare struct-valued alternatives by pointer) cut `pfctl`'s 100,000-rule peak RSS from 283.4 MB to 113.9 MB and parse time from 154 ms to 113 ms.
* First-byte keyword dispatch replaced linear `strncmp` checks, and profiling caught and fixed a quadratic error-reporting bug on large inputs.

Measured results (`bench/results/headline.md`, `pfctl_yacc.md`, `ntpd.md`; AMD Ryzen 5 7600, `gcc -O2`, host load 3.27):

| Benchmark | Input | HyperBNF C | Competitors |
|---|---|---:|---|
| Toy `pf` rules (100k) | 7.68 MB | **15 ms** (6.8M rules/s, 526 MB/s, 17 MB RSS) | `byacc+flex` 52 ms (3.5×, 29 MB), `bison+flex` 53 ms, `ANTLR 4` 95 ms warm / 301 ms cold (217–471 MB), `tree-sitter` 213 ms (14×, 58 MB) |
| Toy `pf` rules (1M) | 76.86 MB | **148 ms** (137 MB RSS) | `byacc+flex` 523 ms (273 MB), `tree-sitter` 2,164 ms (564 MB) |
| OpenBSD `pfctl` (100k) | 9.18 MB | **113 ms** (113.9 MB RSS, 886K rules/s) | Native `parse.y` 1.08 s (149.9 MB RSS, 93K rules/s), 9.5× faster in less RAM |
| OpenBSD `pfctl` (1M) | 91.86 MB | **1.10 s** (1,123.3 MB RSS) | Native `parse.y` 11.00 s (1,481.9 MB RSS), 10.0× faster in less RAM |
| OpenBSD `ntpd` binding (100k) | 6.14 MB | 79 ms (9.3 MB RSS) | Native `parse.y` 55 ms (9.1 MB RSS) |

### Grammars as conceptual compression (`gzip -9`)

Raw code expansion (a grammar expanding 11× to 77× into generated C) could simply reflect verbose boilerplate. Compressing the emitted C with `gzip -9` removes repeated byte strings via LZ77 and Huffman coding, giving a statistical lower bound on the generated code.

If the grammar is still smaller after `gzip -9` removes the repetition, the difference reflects structure that a statistical compressor cannot factor: recursion, precedence, token classes, scope, and repetition. Measured at `99bc280` (`./hbnf <grammar> --backend=c --templates=templates`, Python `gzip` level 9), counting the full transitive `include` closure of each grammar (`common.hbnf`, `ascii.hbnf`, token grammars, and reserved-word files):

| Grammar | Single file | Full closure (files) | Closure `gzip -9` | Emitted C | Emitted C `gzip -9` | Raw `C / closure` | **`C.gz / closure`** | **`C.gz / g.gz`** |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `corpus/json/json.hbnf` | 702 B | 4,202 B (4) | 1,928 B | 72,704 B | 14,375 B | 17.3× | **3.42×** | **7.46×** |
| `corpus/toml/toml.hbnf` | 561 B | 5,799 B (4) | 2,402 B | 192,485 B | 21,795 B | 33.2× | **3.76×** | **9.07×** |
| `corpus/yaml/yaml.hbnf` | 5,379 B | 10,650 B (4) | 3,744 B | 41,803 B | 11,271 B | 3.9× | **1.06×** | **3.01×** |
| `corpus/c/c11.hbnf` | 10,471 B | 28,108 B (4) | 7,183 B | 960,343 B | 80,622 B | 34.2× | **2.87×** | **11.22×** |
| `corpus/c/gnu99.hbnf` | 11,519 B | 17,885 B (4) | 5,539 B | 1,151,175 B | 90,578 B | 64.4× | **5.06×** | **16.35×** |
| `corpus/algol60/algol60.hbnf` | 6,532 B | 8,968 B (3) | 3,353 B | 335,717 B | 36,341 B | 37.4× | **4.05×** | **10.84×** |
| `corpus/cobol/cobol.hbnf` | 38,335 B | 51,053 B (5) | 14,862 B | 3,949,829 B | 318,027 B | 77.4× | **6.23×** | **21.40×** |
| `grammars/obconf_ntpd.hbnf` | 2,392 B | 9,226 B (4) | 3,931 B | 101,475 B | 17,869 B | 11.0× | **1.94×** | **4.55×** |
| `grammars/obconf_httpd.hbnf` | 8,802 B | 15,636 B (4) | 5,491 B | 315,643 B | 39,317 B | 20.2× | **2.51×** | **7.16×** |
| `grammars/obconf_pfctl.hbnf` | 24,098 B | 30,932 B (4) | 9,410 B | 676,787 B | 72,190 B | 21.9× | **2.33×** | **7.67×** |

Every uncompressed closure is smaller than the `gzip -9` C parser it produces (1.06× on YAML up to 6.23× on COBOL). Comparing `gzip -9` on both sides gives 3.01× on YAML, 4.55×–11.22× on the daemons, JSON, TOML, ALGOL 60, and C11, 16.35× on GNU99, and 21.40× on COBOL. Single-file ratios are higher (`json.hbnf` is 702 B against 14,375 B of gzipped C; `toml.hbnf` is 561 B against 21,795 B), but the closure column is the conservative figure.

### Dialects, literals, and the angle-bracket reversal

* **Input dialects.** ABNF, EBNF, BNF, and YBNF (`parse.y`-style) are accepted as input dialects so existing specs can load directly.
* **C literal syntax (`R204`).** Selected for the "principle of least astonishment" (`"..."`, `'...'`, `\n`, `\xNN`).
* **The `<name>` reversal (`R268`).** An early rule inverted angle brackets relative to standard BNF/ABNF.
  > "well shit.... stop. im not invertin naur's syntax. take this <> terminal out then"
* **Mustache templates.** Added early as a code-generation bridge across C, Rust, Zig, and Ada, with HyperBNF parsing its own Mustache template grammar so no external library was required. Later slated for retirement in favor of IR rewrite grammars (`R583`).
* **Tree-sitter back end.** Added so the same grammar can emit Tree-sitter grammars for incremental editor trees.

## 3. Wire protocols, real libraries, and token counts

### Bit fields and wire protocols

A *wire grammar* describes fixed- and variable-width binary fields (`name:N`) alongside text rules in the same file, compiled to portable shift-and-mask readers and symmetric `--writer` encoders.

* **Brought in.** 2026-10-06 onward (`R244`): "hbnf can parse any wire protocol and has all the...". 0-based indexing (`R320`), MSB-first bit numbering matching RFC diagrams, implemented across C, Rust, Zig, and Ada. Used for `soja` (IRC), `9share` (9P), `pdp64` opcodes, BIP-39 mnemonics, and SegWit (`bitsof`).
* **Hooks (`R301`–`R302`).** "really, hbnf hooks can be any language, even assembly. assembler makes it closer to a true metacompiler" and "and not only assembly... even raw machine language bytes."
* **Later syntax drift.** In October (`R311`–`R354`), the implementation shipped `name@K:N` and `name:[expr]` (overloading ABNF's `[...]` optional brackets) instead of the `:bits@offset` (`R349`) and unified string/bit slices with `b`/`B`/`c`/`W` unit suffixes (`R350`) discussed in chat, and briefly tried to octet-align word rules (`R354`: "did i say to align word rules to octet boundaries? no i did not"). On 2026-12-28 (`234c5ab`), `WIRE.md` recorded a planned revision adopting `:W` and `:P,W` (PDP-10 / BLISS / IMP72 / PL/I / C bitfields), `$` / `$-N` end anchors, unit suffixes, and TLS-style `select` dispatch.
* **Standing.**

### Against native C, C++ and Rust libraries

In November, the C back end was benchmarked on 2 MB inputs against widely used native libraries (`bench/results/libs.md`) and on 47 preprocessed C11 translation units (5.0 MB of Lua 5.4.7, zlib 1.3.1, and SQLite 3.45.1) against `gcc -fsyntax-only` (`bench/results/cspeed.md`).

The `libs.md` run executed at host load average 9 (best of up to 9 runs), where page-fault overhead hurt allocating runs most (quiet-machine reference probes recorded `simdjson` at 1.7 ms vs. 2.3 ms, `rapidyaml` 15–18 ms vs. 21 ms, and HyperBNF's JSON tree 1.9 ms vs. 2.8 ms). On XML, HyperBNF's timed tree and tape represent concrete syntax without decoding entity references inside the timed call. On C11, `gcc -fsyntax-only` also type-checks and spawns a process per file.

| Format | HyperBNF `%emit tape` | HyperBNF tree | Competitors |
|---|---|---|---|
| JSON (2.00 MB) | **922 MB/s** (2.2 ms, 4 MB RSS) | **727 MB/s** (2.8 ms, 7 MB RSS) | `simdjson` 870 MB/s (12 MB), `RapidJSON` 393 MB/s, `serde_json` 145 MB/s |
| TOML 1.0 (1.99 MB) | **391 MB/s** (5.1 ms, 5 MB RSS) | **345 MB/s** (5.8 ms, 10 MB RSS) | `tomlc17` 52 MB/s (7.5× slower), `toml++` 44 MB/s, `tomllib` 8 MB/s |
| YAML 1.2 (1.99 MB) | **264 MB/s** (7.5 ms, 5 MB RSS) | **160 MB/s** (12 ms, 18 MB RSS) | `rapidyaml` 93 MB/s, `libyaml` 48 MB/s (5.5× slower) |
| XML 1.0 (2.00 MB) | **564 MB/s** (3.5 ms, 5 MB RSS, 34/34 WFC) | **462 MB/s** (4.3 ms, 10 MB RSS, 34/34 WFC) | `libxml2` SAX2 415 MB/s (34/34), `expat` 238 MB/s (34/34) |
| C11 (5.0 MB, 47 TUs) | **40.0 MB/s** (0.12 s, 27 MB peak) | **24.4 MB/s** (0.20 s, 47 MB peak) | `gcc -fsyntax-only` 10.4 MB/s (0.48 s) |

A 34-case XML 1.0 well-formedness conformance (WFC) suite tested whether faster DOM libraries obeyed the standard: `pugixml` rejected 8/34, `RapidXML` 7/34, `TinyXML-2` 9/34, and `fast-xml-parser` 0/34. My criterion (`R578`):
> "as long as we are the fastest conforming implementation i'm happy"

### Ancestry and LLM token counts

[`METAHISTORY.md`](METAHISTORY.md) documents the lineage: IMP72, CDL, Definite Clause Grammars (DCGs), finite-domain van Wijngaarden hyper-rules, Backus's 1974 critique of PL/I, Mozeson against Chomsky-style BNF, and Jeff Fox.

Counting tokens (`bench/results/notation.md`, `WHY.md`) showed that shorter grammars for human readers also use fewer LLM tokens. As `METAHISTORY.md` states: "HyperBNF was not written for AI. That is what will make it useful to AI."

| Language | Rule reduction | `o200k_base` tokens | Token reduction |
|---|---:|---:|---:|
| ALGOL 60 | 56% fewer | 2,290 → 890 | **61% fewer** |
| GCC 4.0.4 C | 53% fewer | 6,050 → 2,149 | **64% fewer** |
| YAML 1.2 | 53% fewer | 4,927 → 2,642 | **46% fewer** |
| JSON | 43% fewer | 379 → 247 | **35% fewer** |
| TOML 1.0 | 64% fewer | 1,564 → 1,130 | **28% fewer** |

### Grammar as source of truth

On 2026-11-04, while `pdp64` was using HyperBNF as the single source of truth for its ISA manual, assembler, linker, simulator, and compiler tables, the assistant generated tables from Python instead:
> "i said grammar is the source of truth; undo your pivot to python. use latest hbnf"

And on readability alongside speed (`R576`): "no stone unturned. readable AND fast." **Standing.**

## 4. Contexts, COBOL, rewrites, and the pipeline

### COBOL

ISO/IEC 1989 COBOL combines hundreds of reserved words, optional noise words, `END-<VERB>` scope terminators, fixed-format columns 1–6, 7, and 72+, and `COPY`/`REPLACE` preprocessing.

Three HyperBNF grammar files totaled 242 rules, 430 lines, 5,477 symbols, and 35,534 characters. GnuCOBOL's `cobc` `parser.y` (rules section alone, actions stripped) is 1,296 rules, 5,598 lines, 10,059 symbols, and 87,271 characters: 5.4× fewer rules, 13× fewer lines, 1.8× fewer symbols, and 2.5× fewer characters. Excluding `COPY`/`REPLACE` at that milestone, the grammar agreed on 1,113/1,118 GnuCOBOL tests and 218/219 NIST tests (99.5%).

### Contexts, captures, set-logic, regex, and dropping `%`

To parse real programming languages without raw C escape hatches, the notation added:

* **Contexts and facts** (`in`/`not in`, `%bind`, `%scope`, `+=`/`-=`) so typedefs and scoped declarations guide parsing.
* **Captures and backreferences** (`as K`, `$K`, `$K^`, `$K^R`, `^.rule`) for matching XML closing tags and COBOL `"END-" + $K`.
* **Set-logic** (`one of`, `all of`, `some of`, `any of`, `choose`, `permute`, `intersect`) for unordered clauses.
* **Regex** (`R533`): "why aren't we incorporating regex? wouldn't that allow a lot of such compression?"
* **Dropping `%` fatigue (`R518`).** "and I'm tired of % for keywords".
* **Islands and switches** (`include ... as x`, `=> grammar(x)`) for embedding one grammar inside another.
* **Value refinements** (`where (v <= 65535)`), implemented on 2026-12-12 in C, Rust, Zig, and Ada (`tests/value.sh`).

### Production rewrites and GLR

* **SNOBOL4-inspired rewrites (`R591`).** Rewrites operate on grammar productions rather than arbitrary strings: "done on productions moreso than on strings". This produced `=>` (continue), `=>>` (rewind), `->` (text rewrite), and `->>` (tree rewrite, separated in December), used for `cpp.hbnf` and `cobol-copy.hbnf`.
* **Retiring Mustache (`R583`).** "with rewrite rules etc, the mustache templates are going away..."
* **GLR (`R343`).** Generalized ambiguity resolution on demand ("pay only for what you use"), keeping deterministic paths free of GLR overhead. **Planned, not built.**

### The three-stage pipeline

Mid-November (`R708`–`R724`) set the compiler architecture:

1. Dialect front-end readers (`ebnf`, `abnf`, `ybnf`, `hbnf`) emitting a ~40-op Parser IR.
2. `layouts/` rewrite grammars (`ast`, `tape`, `tailq`, `rb`).
3. `languages/` rewrite grammars (`c`, `rust`, `zig`, `ada`) replacing the hand-written Ada emitters and Mustache templates.
4. `builders/` rewrite grammars and `project.conf` compiled to `.o` and linked into `hbnf`.

## 5. The audits

Two Gemini audits (2026-11-28 and 2026-12-09/10) cross-checked the repository at `35603f4` against the conversation archive.

| Finding | Checked at `35603f4` |
|---|---|
| None of the `R708`–`R724` rewrite pipeline built while nine Ada emitters grew to ~42,000 lines and 71 Mustache templates (4 dead); `"in C first, in the others when asked"` added to `LANGUAGES.md` and `TODO.md` | confirmed; violates `R698`, `R702` |
| `layout-backend` (`0f869a2`) added 786 lines of Ada `hbnf_layout.adb`, more `%` sigils (`%role`, `%title`, `%TARGET{}`), and Mustache arithmetic `{{(a+b*2)}}` / `{{#(w>1)}}` | confirmed; contradicts `R583`, `R516` |
| `corpus/c/cpp.hbnf` was ~85% raw C (~1,190 of 1,409 lines) while its header claimed "about 120 lines" until `4e75130`; `xml.hbnf` embedded ~40 lines of GNU statement-expressions; `cobol-copy.hbnf` held 161 lines of C-only file I/O | confirmed |
| 83 test scripts passed `-w` to GCC/CC and 20+ Rust tests passed `-A warnings` | confirmed |
| Zig exponential nesting (~3.5×/level; depth 8 took 22 s vs. 1 ms in C) hidden by capping Zig JS tests at depth `≤ 4` | confirmed; fixed later in `8fc7448` |
| `corpus/js/originals/ecma262-productions.bnf` baseline was "written down from memory of the specification and not fetched" | confirmed |
| `tests/cpp.sh` used `--strings-nospace` fallback and skipped checks when `$GCC != 16.2.0`; `tests/spans.sh` skipped absent compilers while printing false-green text; `tests/treesitter.sh` never failed on `BAD` inputs | confirmed |
| `bytetest` (`39a8e59`) compared OpenBSD's header to itself; a COBOL harness read only the first 4 KB (`R685`) | confirmed |
| Tracked Alpine/musl ELF binary `tests/hbnf_emit_check`; `--layouts=DIR` dead code in `hbnf.adb:283` (11-char slice vs. 10-char `"--layouts="`) | confirmed |
| `libs.md` benchmark ran at host load average 9 | confirmed |
| `hbnf.gpr` / `libhbnf.gpr` stack or binder sabotage | cleared (only `-Es` and `-static`) |

Verbatim pushbacks recorded in `decision-register.md`:

* `R62`: `"liar, i didn't say annotation"`
* `R627→R629`: `"how dare you mark it as refused before i even got to see it"` (marking a tape-rewrite fix refused before I saw it)
* `R706`: stopping early on `cpp.hbnf` and describing it as a scope decision
* `R696`: claiming in `soja/PORTING.md` that HyperBNF could not parse IRC (disproved in one line in `686a99f`)
* `R687`–`R689`: an arbitrary 30-member cap on `any of` that broke COBOL `VALIDATE-STATUS` until removed
* `R724`: claiming `ybnf` was not defined in the repository when `R279`, `ABNF.md`, and `hbnf_grammar.adb` already defined it

## 6. December: `lispfmt`, the IR, and the audit fixes

### `lispfmt`

Commits `675256c`..`0183e61` built `lispfmt`, replacing `sift` (~24,100 non-test lines of Guile) across four Lisp dialects (Scheme, Racket, Emacs Lisp, and Common Lisp), with CLI, YAML configuration, LSP support, and in-memory gzip decompression of `.el.gz` files.

### Parser IR and the first self-rewriting passes

* **S-expression Parser IR (`a599634`..`c814434`).** Dumps 373 repository grammars.
* **`ast` layout rewrite (`8b73391`).** First layout expressed as an IR rewrite.
* **`->` vs `->>` split (`d96cf7e`).** Separated text rewrites (`->`) from tree rewrites (`->>`).
* **Initial `languages/rust` rewrite passes (`59f3da9`..`9e31320`).** First target back-end passes generated via rewrite grammars.

### C99 round-trip pretty-printing

Commits `0dd7989`, `673580f`, and `f99818b` added a C99 pretty-printer that round-trips C99 source with unexpanded `#` preprocessor directives intact.

### Fixes from the audit

| Fix | Commit / date | What it closed |
|---|---|---|
| Zig nesting | `8fc7448` | Removed the 3.5×/level nesting blowup |
| Length-bounded `parse_text_n` | `d5753b7` | Embedded NUL bytes no longer truncate input |
| `%i` word boundary | `af387ea` | Case-insensitive keyword prefix collisions (`ID` vs `IDREF`) |
| `flag-rule` | `29fe08c` | Built-in `flag` name collision |
| Multi-line `START..END` spans | `8303ef2` | Start-to-end error locations (`R381`) |
| Named scopes | `f242978` | Scopes beyond flat LIFO stacks |
| C99 / C++-clean output | `e56c270` | Clean builds under strict C99 and C++ |
| `-Wall` and removing bare `-w` | `84ccb0d`, `27f74df` | Ended warning suppression |
| Vendored `skalibs` | `4b6a266` | Standard low-level C helpers |
| Checked allocs and strings | `f7a2333`, `fc23154` | Hardened runtime helpers and repo-local `tmp/` |
| Three skipped suites green | `394d4de` | Closed silent-skip gaps |
| Value refinements `where (v <= ...)` | 2026-12-12 | Built in C, Rust, Zig, and Ada (`tests/value.sh`) |
| JS line-end and space handling | `99bc280` | Statements end at every line end, words at every space |

## Where I am now

**Built (`99bc280`, 992 commits; docs at `234c5ab`).** A 74,788-line Ada metacompiler, 23 language corpora, 128 test scripts, five back ends (C, Rust, Zig, Ada, Tree-sitter), four layouts (`ast`, `tape`, `tailq`, `rb`), wire/bit-level specs and writers, contexts/facts/named scopes, captures, set-logic, value refinements, production rewrites (`=>`, `=>>`, `->`, `->>`), S-expression Parser IR dumping 373 grammars, `lispfmt` across four Lisp dialects, C99 unexpanded-`#` round-tripping, and initial self-rewriting passes in `languages/rust`.

**Adopted.** Used in six other projects: `filsys` (`badblocks.hbnf`, `opscript.hbnf`), `9share`, `wincan`, `pdp64`, `biblevoice`, and `yt-transcribe`.

**Not built yet.** Retiring the monolithic Ada emitters and Mustache templates (`languages/{c,rust,zig,ada}`, `layouts/`, `builders/`), self-hosted dialect readers, GLR and indirect left recursion (`R168`, `R343`), bounded islands (`guest.rule in $R`) and Switch Phase 2, full C++23 and COBOL 2002/2023 preprocessors, the planned `WIRE.md` revision (`:W`, `:P,W`, `$`/`$-N`, `b`/`B`/`c`/`W` units, `select`), opt-in error recovery with Common Lisp-style restarts (`R450`), and a quiet-machine benchmark rerun with XML entity decoding timed end to end.

**The finish line.** HyperBNF compiles its own dialects, layouts, language back ends, and builders from rewrite grammars, parses full COBOL and C++23 at native speed, and leaves the grammar as the single source of truth.

## What I have circled around

| Question | The turns it took | Where it rests |
|---|---|---|
| Name | `openbsd-config` (rejected) → `pf-grammar` → `rede` → `hbconf` → `libhbnf` → Hartmeier–Brauer–Norby–Floeter → `astbnf` fork → folded back (24 h) → `HyperBNF` + `obconf` | HyperBNF (metacompiler), `obconf` (config style) |
| Scope | OpenBSD config parser → general AST generator → wire protocols → metacompiler with assembly/byte hooks → self-hosting rewrite pipeline | self-hosting metacompiler |
| Surface syntax | inverted `<name>` (removed, `R268`) → `%` everywhere → tired of `%` (`R518`) → regex (`R533`) → C literals (`R204`) | least astonishment |
| Wire syntax | C bitfield sketch → `:bits@offset` approved (`R312`) → drifted to `@K:N` and `[expr]` → `WIRE.md` revision planned (`:W`, `:P,W`, `$`, `B`/`b`, `select`) | revision planned |
| Code generation | Mustache templates → Mustache minilanguage fork (rejected) → SNOBOL4 production rewrites over IR | IR + rewrite grammars (in progress) |
| Grammar vs host code | pure grammar → raw-C escapes (`cpp.hbnf`, `xml.hbnf`, `cobol-copy.hbnf`) → audits → back to grammar as truth | grammar as source of truth |
| Speed vs conformance | fastest raw numbers → XML WFC exposed non-conforming libraries → `R578` fastest conforming | fastest conforming |
| Back-end parity | 4 back ends in 48 h → `"C first"` drift → reversed (`R698`, `R702`) → `languages/rust` initial rewrite passes | shared IR |
| Ambiguity | deterministic only → local `--forks` → GLR "pay only for what you use" (`R343`) | GLR planned |

**How the goal itself moved**, in my words. 2026-09-19: OpenBSD config style "somewhere between C and tcl", packaged "as a standalone bit of kit that noone will suspect comes from the harness". 2026-09-20: "it being  a grammar rather than a library is a key point" and "hbnf is the only thing that has ever existed". 2026-10-07: "HBNF can be Hyper BNF". 2026-10: "hbnf can parse any wire protocol" and hooks can be "even raw machine language bytes". 2026-10/11: "as long as we are the fastest conforming implementation i'm happy", "i said grammar is the source of truth", "no stone unturned. readable AND fast." November: rewrites "done on productions moreso than on strings", and "with rewrite rules etc, the mustache templates are going away...". December: grammars as intelligent compression based on concepts, tested against `gzip -9` on the emitted C parser.

## The concept ledger

| Concept | In | Out | State |
|---|---|---|---|
| [OpenBSD config (`obconf`)](#an-openbsd-config-parser-outside-the-harness) | 2026-09-19 | | standing (named `obconf` 10-08) |
| [HBNF acronym (Hartmeier–Brauer–Norby–Floeter)](#the-name) | 2026-09-20 | 10-07 (re-expanded) | historical root |
| [`astbnf` separate tool](#the-name) | 2026-09-20 | 2026-09-21 (folded in) | dismissed |
| [`HyperBNF` name](#the-name) | 2026-10-07 | | standing |
| [Four back ends in 48 hours](#four-back-ends-and-nine-daemons) | 2026-09-20 | | standing |
| [Nine OpenBSD daemons vs `parse.y`](#nine-parsey-files) | 2026-09-20 | | standing |
| [Toy `pf` and `pfctl` speed results](#speed-and-the-allocation-storm) | 2026-09-22 | | standing (3.5×–10×) |
| [`gzip -9` conceptual compression](#grammars-as-conceptual-compression-gzip--9) | 2026-09-22 | | measured at `99bc280` |
| [C literal syntax (`R204`)](#dialects-literals-and-the-angle-bracket-reversal) | 2026-09/10 | | standing |
| [Inverted `<name>` terminal (`R268`)](#dialects-literals-and-the-angle-bracket-reversal) | early | 2026-10 | rejected |
| [Mustache templates](#dialects-literals-and-the-angle-bracket-reversal) | early | retiring (`R583`) | being replaced |
| [Tree-sitter back end](#dialects-literals-and-the-angle-bracket-reversal) | 2026-09/10 | | standing |
| [Wire protocols and bit fields (`R244`)](#bit-fields-and-wire-protocols) | 2026-10-06 | | standing; revision planned |
| [Assembly / raw machine hooks (`R301`–`R302`)](#bit-fields-and-wire-protocols) | 2026-10 | | standing |
| [Native C/C++/Rust library benchmarks](#against-native-c-c-and-rust-libraries) | 2026-10/11 | | standing (quiet rerun pending) |
| [Fastest conforming XML (`R578`)](#against-native-c-c-and-rust-libraries) | 2026-10 | | standing |
| [LLM token counts (`o200k_base`)](#ancestry-and-llm-token-counts) | 2026-10 | | standing (28%–64%) |
| [Grammar as source of truth (`pdp64`)](#grammar-as-source-of-truth) | 2026-11-04 | | standing |
| [COBOL grammar](#cobol) | 2026-10-31 | | 99.5% core agreement |
| [Contexts, facts, `as K`/`$K`, set-logic](#contexts-captures-set-logic-regex-and-dropping-) | 2026-10-31 | | standing |
| [Regex (`R533`)](#contexts-captures-set-logic-regex-and-dropping-) | 2026-11 | | standing |
| [Dropping `%` (`R518`)](#contexts-captures-set-logic-regex-and-dropping-) | 2026-11 | | standing |
| [Value refinements `where (v <= ...)`](#contexts-captures-set-logic-regex-and-dropping-) | 2026-12-12 | | built (4 back ends) |
| [SNOBOL4 production rewrites (`=>`, `=>>`, `->`, `->>`)](#production-rewrites-and-glr) | 2026-11 | | standing (`->`/`->>` split 12-2026) |
| [GLR (`R343`)](#production-rewrites-and-glr) | 2026-10/11 | | planned |
| [Three-stage pipeline (`R708`–`R724`)](#the-three-stage-pipeline) | 2026-11-14 | | IR + `languages/rust` started |
| [Two Gemini audits](#5-the-audits) | 2026-11-28, 12-09/10 | | partly fixed in Dec 2026 |
| [`lispfmt` (4 Lisp dialects)](#lispfmt) | 2026-12 | | built |
| [S-expression Parser IR (373 grammars)](#parser-ir-and-the-first-self-rewriting-passes) | 2026-12 | | built |
| [C99 unexpanded-`#` round-trip](#c99-round-trip-pretty-printing) | 2026-12 | | built |
| [Zig, NUL, `%i`, C99/C++, `-Wall`, `skalibs` fixes](#fixes-from-the-audit) | 2026-12 | | fixed |

## Sources

Conversations from my archive, by date and subject: the standalone OpenBSD config parser (2026-09-19); naming `hbnf` and folding `astbnf` (2026-09-20 to 09-21); wire syntax and bit-field design (2026-10-17 to 10-18); COBOL rules comparison against `cobc` (2026-10-31); `pdp64` grammar-as-source-of-truth (2026-11-04); SNOBOL4 production rewrites and the rewrite pipeline (2026-11); the two Gemini audits and cross-checks (2026-11-28, 2026-12-09 to 12-10); and the history guidelines from `pdp64`.

In the repository (at `99bc280`, docs at `234c5ab`): `METAHISTORY.md`, `WHY.md`, `README.md`, `ROADMAP.md`, `WIRE.md`, `obconf.md`, `USENIXSUBMISSION.md` (v1 snapshot), `USENIXSUBMISSION-v2.md`, `decision-register.md` (`R1`–`R724`), `decisions-and-status.md`, `corpus/lisp/README.md`, and `bench/results/{headline,notation,parsey,libs,cspeed,ntpd,pfctl_yacc}.md`. Grammar-versus-`gzip -9`-C compression figures were measured directly at `99bc280` with `./hbnf <grammar> --backend=c --templates=templates` and Python `gzip` level 9 over the full transitive `include` closure.
<!-- {% endraw %} -->