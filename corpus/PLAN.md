# Corpus Grammars Plan (`corpus/`)

> **Purpose:** Tracks remaining grammar-specific work across data formats, markup, scripting, RFCs, and wire protocols — kept separate from the HBNF generator/engine roadmap in [`../ROADMAP.md`](../ROADMAP.md).
>
> **Dedicated Language Grammar Plans:**
> - COBOL (85/2002/2014/2023): [`cobol/PLAN.md`](cobol/PLAN.md)
> - C & C Preprocessor: [`c/PLAN.md`](c/PLAN.md)
> - C++ (through C++23): [`cpp/PLAN.md`](cpp/PLAN.md)
> - ALGOL 68: [`algol68/PLAN.md`](algol68/PLAN.md)

---

## 1. XML (`corpus/xml/`)

- [ ] **Bounded-entity well-formedness (`§26/41`, needs bounded islands `guest.rule in $R`):** Parse an entity's replacement text as `content` when referenced — covering markup balance (`<!ENTITY e "<b>">`), `<` or unparsed entities inside entity text, `&#38;#0;`, external subset & conditional sections, and namespace constraints beyond lexical checks (`corpus/xml/tests/loose`).
- [ ] **Restore Rust, Zig, and Ada generation (`§26/40`):** Replace the ~35 lines of C-only entity-recursion `%where{}` code in `xml.hbnf` with grammar facts (`tag.attr`) so all 4 backends generate conforming XML.
- [ ] **Expat 2.7.1 oracle mismatch (`tests/xml-diff.sh`):** Pin the oracle expat version or explicitly handle the 4 malformed XML declarations (`xml-decl-version-{empty,letters,major,no-minor}.xml`) and mutations that expat 2.7.1 accepts while HBNF rejects.
- [ ] **Conformance & speed:** Grow `bench/xml-conformance.sh` (encodings, `DOCTYPE` forms, namespaces); benchmark silent variants (`§26/64`) and `Branch_First` failing-trial precheck; verify *"fastest conforming XML parser"* claim on a quiet machine (`ROADMAP.md` §6 Q16).

## 2. HTML, JavaScript & CSS (`corpus/html/`, `corpus/js/`, `corpus/css/`)

- [ ] **HTML islands (`html-islands.hbnf`, `CONTEXTS` §27):** Once island own-`ws` and bounded islands (`js.program in $R`, `css.stylesheet in $R`, `css.declaration-list in $R`) land in the engine, wire real `corpus/js/js.hbnf` and `corpus/css/css.hbnf` into `html-islands.hbnf` and pass the browser `<script>` test (`var a = "</script>";`).
- [ ] **HTML oracle gaps:** Review and close valid discrepancies in `corpus/html/tests/oracle-stricter/` against `html5lib`.
- [ ] **JavaScript (`corpus/js/`):** Close known gaps against V8 / `test262` (see `corpus/js/README.md`); remove `*inl` / `a b | a` workarounds once `§26/46`–`48` land; integrate `js-unicode.hbnf` cleanly once `§26/50` (126 MB table blowup) is fixed.
- [ ] **CSS (`corpus/css/`):** Close known gaps against `tinycss2` (see `corpus/css/README.md`); simplify `whitespace none` workaround if lookbehind/blank-reporting is added (`§26/42`).

## 3. Data Formats: JSON, TOML, YAML (`corpus/json/`, `corpus/toml/`, `corpus/yaml/`)

- [ ] **UTF-16 escapes in JSON (`CHARLAYER` I3):** Add `\uXXXX` surrogate-pair handling once UTF-16 support lands in the engine.
- [ ] **Tape & multi-backend parity:** Extend `--layout=tape` to `str`, `bool`, `flag`, and fixed-width numbers across Rust, Zig, and Ada (`ROADMAP.md` Phase 4).
- [ ] **YAML edge cases:** Investigate the remaining 5 of 94 invalid YAML test-suite cases.
- [ ] **Grammar cleanups & migration (`R648`):** Migrate `|` to `/` where unordered (`--lint`) with byte-identical C output; re-benchmark on a quiet machine (`bench/libs.sh` → `bench/update-docs.sh`).

## 4. Other Markup, Query & Utility Grammars

- [ ] **SGML (`corpus/sgml/`) & GraphQL (`corpus/graphql/`):** Identify or build differential test oracles; recheck SGML keyword boundaries once `§26/34 & 51` are fixed.
- [ ] **Markdown → Typst (`corpus/markdown/`):** Expand CommonMark coverage; consider writing the full rewrite-based Markdown-to-Typst grammar (`CONTEXTS` §25).
- [ ] **IMP72 (`corpus/imp72/`):** Cancelled as an HBNF target (IMP72 gets its own compiler).

## 5. RFCs, Wire Protocols & Daemon Configs (`corpus/rfc/`, `grammars/`)

- [ ] **Corpus layout cleanup:** Organize wire/config grammars into `corpus/{ipv4,arp,ipv6,icmp,obconf}` (currently split across `tests/wire/` and `grammars/obconf*.hbnf`).
- [ ] **OpenBSD `parse.y` daemons (`grammars/obconf_*.hbnf`, `bindings/`, `tests/bytetest/`):** each `parse.y` replaced by a grammar whose output is byte-identical, to show that HyperBNF covers what yacc does (jets can emit the same code, or yacc-style state machines, beside the default parsers).
  - On disk (9): `bgpd`, `dhcpleased`, `httpd`, `ldpd`, `ntpd`, `pfctl`, `relayd`, `snmpd`, `unwind`; byte-identical harnesses on `ntpd` and `unwind` only.
  - Missing (3): `ospfd`, `smtpd`, `vmctl`.
  - These grammars are C only, and that is fine (the author, 2027-01-01).
  - For each daemon also a `tape` and an `ast` variant, measured for speed and memory against OpenBSD's `parse.y`.
- [ ] **OpenBSD `imsg` wire grammar (`R58`):** Add an `imsg` header grammar with explicit magic numbers as the canonical binary-protocol test case.
- [ ] **RFC corpus (`corpus/rfc/`):** Add `LWSP` to `grammars/common.hbnf` (removing duplicate in `corpus/rfc/rfc5234-1.hbnf:42`) and expand RFC copy-paste conformance vectors as new dialects/features land.
- [ ] **PDP-64 opcode/chart layouts:** Migrate `examples/pdp64` (`layout-backend` prototype) onto the Phase 4 rewrite-based `layouts/` system once enum-typed bit fields (`sub:4 of sub-LDU-B28-1`) and `<pdp64/16>` naming (`§26/70`–`71`) are settled (`R581`, `R603`).

## 6. Lisp formatters and linter (`corpus/lisp/`)

- [x] **Formatters for Scheme, Racket, Emacs Lisp and Common Lisp as rewrite grammars, and three lint rules:** see `corpus/lisp/README.md`; `tests/lisp-fmt.sh`.
- [x] **Formatter options:** `dangling`, tabs, `blank-lines: one`, `brackets: parens|preserve` (flags of `fmt.c`).
- [x] **`comment-align` and `sort`** (flags of `fmt.c`; sift's unit-test pairs and a sweep of 7,000 files).
- [x] **Project `indent-rules` and the indentation width** (`--indent-rule=NAME=SPEC`, `--indent=N`).
- [ ] **Options in a `sift.yaml` read by an hbnf grammar** (`grammar/`, `make regen-parsers`), and sift's `indent-rules` subcommand (prints the table, or Emacs properties).
- [ ] **Rewrite cost:** splices in place are quadratic on multi-MB texts (18 s for 14 MB); an output buffer that is built forward, or a gap buffer, would make them linear.  A place inside a rewritten region maps to the region's start (`hbnf_walk`); a mapping that keeps the offsets inside a copied region would let a grammar rewrite a whole form.
- [ ] **NUL in the text:** `parse_text_n` for the C backend (the Emacs Unicode tables hold NUL bytes).
- [x] **Codepages in the formatter:** byte-level scanners and `--encoding` (Latin-1, EUC-JP, Shift_JIS, GBK, Big5), no conversion.
- [x] **A list of words as the input (the author's idea, 2026-12-10):** `parse_text_n` takes the length of the text, so the arguments of a command line are `a\0b\0` and NUL is the word boundary (`grammars/optarg.hbnf`, `runtime/hbnf_argv.h`: `hbnf_argv_join`, `hbnf_argv_number`).  Left, if wanted: a generated `parse_argv(argc, argv, ...)`, and a built-in word boundary like `eol`; a grammar with rewrites still reads a text that ends at its first NUL.
- [ ] **Codepages in the engine (hbnf):** a charset is a unit of matching, like octets and UTF-8 code points, and not a conversion: `utf-8` strict (default), `bytes` (every byte a unit, never fails), and multi-byte units whose value is the byte sequence; per file and per island like `whitespace` and `sensitivity`; C backend only, other backends refuse with a located error; `hbnf_set_charset` at run time for the root grammar.  No Unicode mapping and no escape characters.  Syntax awaits the author (deferred, 2026-12-10); see ROADMAP.md:205 (`charset`, R28, R351).
- [x] **Scope lint spike:** sift's unused-binding, unused-argument and duplicate-binding (`scheme-scope.hbnf`, 24/24 of its cases) and shadowing with contexts (`scheme-shadow.hbnf`); see `corpus/lisp/README.md`, "Scope rules".
- [ ] **Lint:** `composition`; a scope-aware unused-binding (per-binding state: C with a frame stack); the binding forms of the other dialects (`do`, `case-lambda`, `define-record-type`, CL `loop`) as productions; sharing one C reader between the formatter and the checks (`scheme.hbnf` refuses non-UTF-8 files); `%where` code that sees its tags would let more of the pattern be grammar.
- [ ] **Start rule of an including file:** a file that only includes another and has no rule of its own takes the included file's `%start`; stating that in `REFERENCE.md` would save a guess.
