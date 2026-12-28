# HyperBNF: Compact, Fast Configuration Parsers from Extended ABNF

*System design paper (draft).  Target: USENIX ATC / LISA.*

## Abstract

Configuration file parsers are the unglamorous workhorses of systems software:
every daemon ships one, and they are almost all written the same way — a
hand-written lexer plus a yacc grammar [2, 3].  This paper presents **hbnf**, a schema-driven
parser generator built on an extension of RFC 5234 ABNF.  A schema is a
grammar; hbnf compiles it to a self-contained parser (declarations, lexer, and
parser in one file) in C, Rust, Zig, or Ada, with the C backend exposed to
Python, Ruby, Perl, and newLISP over FFI.

The design departs from the classic lex/yacc split in one way that matters:
the lexer is not a separate, fixed stage.  Token definitions live in the
grammar, expressed either as character-level ABNF (the general, executable
spec) or as a hand-written scanner function — a *scanner action* — that is dropped in for
speed and cross-checked against its ABNF twin.  Moving the lexer into the
parser this way lets a grammar distinguish `a > b` from a bareword containing
`>` using ordinary rules, and lets a MIME type or a money amount be written as
`str "/" str` or `1*DIGIT "." 2DIGIT` without touching any lexer code.

hbnf is evaluated on a synthetic pf-style firewall ruleset — the motivating
workload, where production rulesets exceed 100,000 rules.  On a five-field
pf-style schema the generated C parser consumes 100,000 rules (7.7 MB) in
15 ms (6.8 M rules/s, 526 MB/s, 17 MB peak RSS); the full pfctl grammar
takes 0.1 s and 116 MB for 100,000 real rules.  The same grammar notation compresses OpenBSD's
httpd configuration grammar from 2,490 lines of parse.y (63 rules, 79 keyword
tokens) to 185 lines, comments and blank lines left out (§6).

## 1. Introduction

Every UNIX daemon needs to read a configuration file, and the tradition is to
write a lexer and a yacc grammar by hand for each one.  OpenBSD's tree [6] is the
purest expression of this: more than a dozen daemons — pfctl, bgpd, httpd,
ntpd, unwind, dhcpleased, and others — each ship a `parse.y` with a hand-written
`yylex()`.  Those lexers are near-identical copies of one another, a few
hundred lines of `lgetc`, keyword tables, and `strtonum`; the grammars share
one skeleton (a top-level list rule, `TAILQ`-driven actions, a `yyerror`
handler).

Two things make this pattern expensive.  First, it is *repetitive*: the same
lexer is rewritten for every program, and the grammar is a third again as long
as the config language it describes.  Second, it is *stiff*: the split between
lexing and parsing is baked in.  A token is whatever the lexer decides to
collapse, and the grammar can only match what the lexer hands it.  When a
language wants `1.2.3.4` to be an IPv4 address, or `1.50` to be a money amount,
the lexer grows a special case (`allowed_to_end_number` in OpenBSD's lexer is
exactly this, and it is a hack).

hbnf is built around a different premise: **a token is a grammar rule over
characters, and the lexer is generated from the grammar's token definitions,
not written separately.**  ABNF (RFC 5234 [1]) is already a character-level
notation — its core rules are `DIGIT`, `ALPHA`, `SP`, `DQUOTE`, and its
literals are strings of characters.  The schema language is ABNF, extended with
the typed, named subrules a parser generator needs; the whole parser is emitted
from that schema.  Where hand-written speed is required — a
token that appears a million times — the schema can name a hand-written scanner
function as that token's definition, cross-checked against a BNF twin.  The result matches the readability of a grammar
notation with the speed of a hand-written lexer.

Contributions:

1. An extension of ABNF into a parser-generator schema language (typed named
   subrules, repetition, alternation, multi-line rules, and prologue and
   epilogue code blocks from which a grammar writes an OpenBSD-style
   `parse_config` entry point around a shipped driver, with a point-of-error
   handler).
2. A design that moves lexing into the parser: token definitions are BNF over
   code points, with hand-written scanner functions ("scanner actions") as a
   speed-equivalence escape hatch, cross-checked against the BNF.
3. Four code generators (C, Rust, Zig, Ada) and an FFI story for dynamic
   languages, with a benchmark on 100k-rule firewall rulesets.

## 2. Background

### 2.1 ABNF

ABNF (RFC 5234) is the grammar notation behind the IETF's protocol
specifications.  A grammar is a set of *rules*:

```
rule    =  alternation
alternation = concatenation *( "/" concatenation )
concatenation = repetition *( repetition )
repetition = [ repeat ] element
repeat  = 1*DIGIT / ( *DIGIT "*" *DIGIT )
element = rulename / group / option / char-val / num-val / prose-val
```

Its appeal for configuration is that it is *already* a character-level
notation: `ALPHA`, `DIGIT`, `HEXDIG`, `SP`, `HTAB`, `CR`, `LF`, and `DQUOTE`
are defined as single-character classes, and a literal `"example"` is a string
of characters, not a token.  What ABNF lacks is everything a parser generator
needs beyond matching: it has no notion of a *value*, a *type*, or a *tree* —
a rule matches or it does not, and the spec deliberately stops there.

### 2.2 The lex/yacc split, and why it exists

Separating lexing from parsing is a genuinely principled engineering decision,
not an accident of history.  A lexer recognizes a *regular* language (it is a
deterministic finite automaton); a parser recognizes a *context-free* one (it
is a pushdown automaton).  The split buys three things: the parser's grammar
stays readable because it reasons about word-sized tokens rather than
characters; the lexer is a simple, fast table-driven loop; and the whole thing
is easier to make deterministic.

But nothing about the input forces the split.  A character is a perfectly
good token.  If you feed a yacc-style parser characters instead of words, it
still works — it just matches `1*ALPHA` instead of a single `IDENT` token.
The real question is not "must there be a lexer?" but "who decides what a word is?"  In
the classic split, the lexer decides, once, globally, by way of a hard-coded
word-character set.  That one global decision is what makes `1.2.3.4` (or
`a>b`) need a lexer special case.

### 2.3 The OpenBSD parse.y pattern

OpenBSD's config parsers are the concrete starting point for this work.  Each
`parse.y` is a hand-written `yylex()` plus a yacc grammar whose actions build
`TAILQ` lists.  The lexers differ only in their keyword tables and a few
domain quirks (pfctl and bgpd have an operator switch; the rest are identical
in shape).  The grammars differ more — each encodes one daemon's config
language — but they share a skeleton: a `%token` keyword table, a top-level
list rule, `TAILQ` action code, and `yyerror`.  Two details matter:

- **Domain-specific tokens are validated in actions, not lexed.**  An IP
  address, a MAC address, an OID are lexed as a plain STRING or NUMBER and
  checked with `inet_pton`/`strtonum` in the grammar action.  The lexer's
  `allowed_to_end_number` flag exists to re-lex a digit run as a string when
  the next character is a word character, so `1.2.3.4` becomes one STRING that
  the action can hand to `inet_pton`.

- **The result is fast.**  pfctl parses 100k-rule rulesets in a few hundred
  milliseconds because the lexer is a hand-written loop and the grammar is
  LL(1)-ish, with no backtracking.

- **There is no generic "conf tree".**  The yacc actions *are* the config
  builder: they call helper functions (`new_peer()`, `new_filter()`,
  `add_mrt()`, …) that allocate and link nodes directly into the daemon's own
  `struct *conf`, mutating it incrementally as the shift/reduce runs.  hbnf
  inverts this — the parser returns a typed tree and the program walks it
  afterward.  For configuration that is the same work split across two phases;
  for a parser generator it is the difference between a grammar welded to one
  daemon's struct layout and a grammar that is reusable and self-describing.

hbnf's goal is to get that speed and that clarity from a *declarative* schema,
without the hand-written lexer and without the token-level straitjacket.

## 3. Design

### 3.1 Schema = grammar + types

A HyperBNF schema is an ABNF grammar in which a rule's *name* carries its type.
Consider a minimal server config:

```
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

Three things are happening that plain ABNF does not do:

1. **Named subrules become typed fields.**  `server` has fields `name`, `listen`,
   `root`, `redirects`, `aliases`, `tls`; the generator emits a struct (or
   record/enum) whose members are those rules' types.  A rule that is a
   literal alternation (`"in" | "out"`) becomes an enum; a rule that is a
   repetition (`1*alias`) becomes a list.

2. **Core rules are typed sugar.**  `str`, `word`, `int`, `u16`, `flag`, and
   the `u8..u64`/`i8..i64` families are built-in *scalar* rules with known
   representations (`const char *`, `long long`, `uint16_t`, `bool`, …).  They
   are not magic: as §4 explains, each is sugar over the character stream.

3. **Match-and-skip literals.**  Quoted literals in a sequence (`"on"`,
   `"port"`) are matched and discarded, exactly as keyword terminals in yacc.
   They do not become fields.

The generator emits a *self-contained* parser: forward declarations of every
type, the type definitions in dependency order, the `parse_<rule>` functions,
and the lexer — one compilable file per backend.

### 3.2 The config entry point and the point-of-error handler

For the OpenBSD use case, a grammar writes a `parse_config(filename)` entry in
its epilogue, around a shipped driver, that matches the
shape of a daemon's existing config loader: it reads the file a statement at a
time and hands each to the grammar's actions, with an overridable error
handler.  The handler is
invoked at the point of error with the message and a caret rendering of the
exact position — line, column, and the offending token underlined:

    on wg0 port oops
                  ^

The daemons' own `yyerror` does not do this: it logs `file:line: message` from
the lexer's line counter, with no column and no caret, so a mistake in the
middle of a long line is reported only by line number.  The caret is thus a
small but real improvement over the convention it replaces, and it extends
naturally to a *span*: an "unclosed `{`" error can point both at the token that
failed to match and at the opener that began the production — which is what the
reader actually needs when the two are not on the same line.  The same entry
point is what the FFI bindings expose (`conf_ptr()` returns the parsed root).

The wrapper reads a config the way `yyparse` does, one statement at a time
(the schema's `statements` directive).  The file is read a block at a time, a
statement ends at a newline outside braces, and each is lexed, parsed and, in
a daemon binding, handed to the actions and freed before the next is read.  A syntax error is reported and the parse
goes on with the next statement, so every error in the file is reported, as
parse.y's `error` rule does.  `macros varset` and `includes include` name the
rules whose statements define a macro and include a file, which gives parse.y's
`$name` expansion and `include`.  Holding one statement at a time is what
brings the ntpd binding's memory to byacc's: on a 100,000-sensor config
peak RSS is 9.3 MB, against 9.1 MB for ntpd's parse.y through byacc
(§6 has the times).  An earlier version that tokenized and parsed the whole
file at once needed 82 MB on a 7 MB config (measured when the design changed;
not regenerated).  The parse tree is the same daemon struct either way.

### 3.3 Where the notation departs from ABNF

The reader takes RFC 5234's syntax: repetition (`*`, `1*`, `n*m`, `*m`),
`[...]`, `;` comments, `=/`, `%d13.10`, a rule going on to an indented
line, and `<prose-val>`, which stops generation with the line and a caret
if the parser would use it.  What differs:

- **Ordered choice.**  `|` separates alternatives and means PEG's ordered
  choice, which is how parse.y grammars are read: the first alternative that
  matches wins.  A later alternative that begins with the whole of an
  earlier one could never match, and is refused.  ABNF's `/` means union;
  hbnf takes it where the two agree, between alternatives of one character
  each, and refuses it elsewhere for now.
- **Multi-line rules.**  A line that starts with `|` continues the rule, as
  an indented line does, so a long alternation reads as a column of
  alternatives rather than one horizontal line — which is what makes the
  httpd grammar (§5) readable.
- **Case.**  A literal is case-sensitive, like a parse.y keyword, and so is
  a rule name; `%i"…"` (RFC 7405 [13]) matches any case, and a file that says
  `sensitivity %i` reads its literals and rule names as ABNF does.
- **Tokens.**  A literal matches one token of the generated lexer, so
  `"!="` needs a character rule (`NE = '!' '='`) rather than a literal.
- **Left recursion.**  `xs = xs "," x | x`, as parse.y writes lists, is read
  as a loop.
- **Unicode.**  Character rules decode UTF-8 and match code points, so a
  range like `%x20-10FFFF` matches multi-byte characters; the emitted
  parsers emit UTF-8.

## 4. Moving the lexer into the parser

The central idea is that the token definitions are themselves grammar rules,
and the lexer is generated from them.  This collapses the classic split.

### 4.1 The character stream

The generated lexer is minimal: it skips whitespace and comments and emits one
token per *code point*, with quoted strings the only composite token it still
forms on its own.  Everything else — barewords, numbers, operators — is left
to the grammar.  A bareword is just a rule:

```
bareword = 1*( ALPHA | DIGIT | "." | "_" | "-" )
```

and a number is `1*DIGIT` with an optional sign.  This is why the "who decides
what a word is" question disappears: the grammar decides, per rule, and two
rules can disagree (`mailaddr` includes `@`, `bareword` does not) in a way a
single global word-character set cannot express.

### 4.2 `a>b`, and CSTRING as sugar

The motivating micro-example is `a > b` with no whitespace.  At token level,
the lexer must be *told* that `>` is not a word character, so `a>b` lexes as
`a` · `>` · `b`.  At character level the grammar says so:

```
comparison = bareword ">" bareword
```

The bareword rule stops at `>` because `>` is not in its alternation.
No lexer knowledge of operators is needed, and — crucially — the boundary can
differ per rule.

The same logic reaches quoted strings.  A C string is a regular language:

```
str = DQUOTE *( %x20-21 | %x23-7E | ( "\" DQUOTE ) ) DQUOTE
```

so it too is sugar over the character stream, not a lexer special case.  The
*decoding* of escapes (`\n` → newline) is an action, not a matching concern.

### 4.3 Types of token definition

A token definition can be written three ways, and all three compile to the
same thing — a scanner `scan(src, pos) -> (kind, len) | no-match`:

1. **BNF over characters.**  `int = ["-"] 1*DIGIT`, `money = 1*DIGIT "." 2DIGIT`.
   The general case; compiled to a scanner by the generator.
2. **An inline scanner action — a hand-written scanner, right in the schema.**  A token
   defined by a raw code block, interleaved with the rules:

       ipv4 = {
           size_t n = 0;
           while (n < len && isdigit(s[pos + n])) n++;
           if (n == 0 || n > 3) return 0;
           /* ... three more octets, then return the match length ... */
       }

   The block is target-language code, copied verbatim into the generated
   parser as the body of a `scan(s, pos, len)` function.  It lives next to the
   rule it implements rather than in a separate file — the fast path,
   byte-for-byte as fast as a hand-written `yylex`.
3. **A refinement.**  `u16 = int where (v <= 65535)`, `port = u16 where (v != 0)`.
   Reuses another token's scanner (scanner action *or* BNF) and applies a predicate.  This
   is the declarative form of OpenBSD's "lex a string, validate in the action",
   and it composes.

There is no separate token-array lexer complicating the pipeline: each rule
invokes its run-level scanners (or inline scanner action) directly over the
current source slice, with ordered choice breaking ambiguities in declaration
order.

A schema declares its scanner action language on the first non-comment line
(`language C|Rust|Zig|Ada`), and may carry a raw `{ ... }` *preamble* before
the rules and a raw `{ ... }` *epilogue* after them — yacc's prologue and
epilogue, interleaved with the grammar.  Both are emitted verbatim; a scanner action is
the per-token form of the same verbatim block.

### 4.4 Scanner actions, and why they are safe

The word "scanner action" is borrowed deliberately: a scanner action is a hand-written implementation
of something that also has a *formal* definition, and the two must agree.  A
token can be given both a BNF definition (the executable spec) and a scanner action (the
optimization):

```
ipv4 = 1*3DIGIT 3("." 1*3DIGIT)          ; spec — the executable definition
ipv4 = { ...hand-written scanner... }   ; scanner action — the fast path
```

The generator — or a test harness — cross-checks them over a corpus, turning
the classic scanner action failure mode (a hand-written scanner drifting from its spec)
into a check instead of a silent bug.  This is what makes hand-writing a
scanner for a hot token acceptable: the spec stays in the schema, and the
optimization is verifiable.

The IPv6 scanner action is the worked example.  Its fallback is one readable line:

    ; ipv6 — 1*4hexdig *( ":" 1*4hexdig ), with "::" allowed
    ipv6 = { …hand-written scanner… }

A first cut wrote the scanner as "hex digits and colons, either one" — which
looks right but over-matches: `em0`, `from`, and `beef` are bare words that
begin with a hex letter, and a scanner that accepts a lone hex letter splits
`em0` into `e` + `m0`, breaking every `a`–`f` keyword and interface name.  The
fallback is what surfaced the bug: the spec plainly requires a colon, so a scanner action
that matches a colon-less bare word is *visibly* wrong, and the fix falls out
of the spec directly — require a colon (`colons > 0`).  That is the point of
keeping the fallback in grammar rather than in a prose comment or in the
scanner's own head: "does the scanner action match its spec?" becomes a question answered
by reading one line of hbnf beside the scanner action, not by re-deriving a hand-written
C loop.  The scanner action and its fallback sit adjacent in the schema, so any drift between
them is the bug, found at the schema before it reaches a mis-parsed config.

An inline scanner action is written in one target language, so it names its backend — or
sits beside the BNF spec, which the other backends compile.  A schema
meant for more than one language can carry per-language blocks, but the
recommended style is a BNF spec plus at most one hand-tuned scanner action for the
backend that actually gets deployed.

### 4.5 Why this does not cost speed

The worry with character-level parsing is that it means one token per character
and one heap allocation per character.  It does not have to.  The scanner
contract is `(kind, len)` over a source slice, not a pile of per-character
tokens; a run-level scanner (a bareword, a number) is emitted as a tight loop
over the slice, and only the *result* is materialized.  The character-stream
parser measured in §6 reads the text in place — no token array, no
per-character allocation — and parses four million toy rules a second.  Scanner actions exist for the cases where a
hand-written loop genuinely beats a generated one — the same reason OpenBSD's
hand-written `yylex` beats a table-driven flex lexer.

### 4.6 From slice to value

Matching a span of text is only half the job: the slice still has to become a
typed value, and the two steps stay separate.  The scanner (the lexer, or a
scanner action) classifies a span and returns `(kind, length)`; it never looks at the
value.  The parser matches those kinds to build the tree.  Only then does a
per-type *converter* turn a slice's characters into a value, and it always
receives the slice **whole**, as one contiguous string — never re-tokenized:

    port  = u16   ->  (uint16_t) strtoull(slice, NULL, 10)
    count = int   ->  atoll(slice)
    rate  = float ->  strtod(slice, NULL)
    name  = str   ->  the slice itself (copied, or a zero-copy reference)
    flag  = flag  ->  strcmp(slice, "yes") == 0 || ...

Structs and enums are not converted — they are *built*.  A struct is the
parser recursing over sub-rules and filling fields, each leaf converted by its
own converter; an enum maps a literal alternation to a tag.  The same split
holds inside a scanner action: its `{ }` block is a scanner, its value is the slice's
text unless it declares a converter of its own — classify with a scanner,
interpret with a converter, in both cases over one whole slice.

### 4.7 Binary wire: the same idea over octets

The lexer's unit is a code point because configuration is text.  A binary
protocol is the same problem one level down: the unit is an **octet**, and a
"token" is a fixed-width field reader instead of a character class.  A field is
`name:N`, C's bitfield spelling with N in **bits**, packed the way a reader of the RFCs
expects: left to right as written, first field in the most significant
bits, big-endian, adjacent sub-byte fields coalescing into octets.
Read top to bottom, matching the RFC's packet diagram:

    ; Ethernet II (RFC 894) — 6 + 6 + 2 octets
    ethernet   = dst:48 src:48 ethertype:16 payload:*u8
    ethertype  = 0x0800 | 0x0806 | 0x86DD      ; IPv4 · ARP · IPv6

    ; ARP (RFC 826) — pure fixed-width (Ethernet + IPv4 case)
    arp = htype:16 ptype:16 hlen:8 plen:8 oper:16
          sha:48 spa:32 tha:48 tpa:32

    ; IPv4 (RFC 791) — one 32-bit word per line
    ipv4 = version:4 ihl:4 tos:8 total_length:16
           identification:16 flags:3 frag_offset:13
           ttl:8 protocol:8 header_checksum:16
           src:32
           dst:32
           options:*u8 payload:*u8

    ; TCP (RFC 793) — RFC 3168 (CWR/ECE) and RFC 3540 (NS) take three reserved bits
    tcp = src_port:16 dst_port:16 seq_num:32 ack_num:32
          data_offset:4 reserved:6
          urg:1 ack:1 psh:1 rst:1 syn:1 fin:1
          window_size:16
          checksum:16 urgent_pointer:16 options:*u8 payload:*u8

    udp = src_port:16 dst_port:16 length:16 checksum:16 payload:*u8

C bitfields are layout-undefined, so no C struct is emitted; the emitter
generates the shift-and-mask the daemons hand-write (`vihl >> 4`,
`vihl & 0x0F`), portable across compilers and byte orders.  A `name:N` field is
layout only — §4.6's converter turns its bits into a value: `src:32` renders
dotted-quad, `dst:48` six octets (spelled `dst:[6]` when octets read better).
The demos leave open length-bounded payloads (`total_length − ihl·4` octets, not
"the rest"), tag dispatch on a field value (EtherType choosing the payload
type), and checksums — the three gaps any binary protocol engine must close.
Bit fields are implemented in the C and Rust backends (2026-10-17), in the one
notation, with no mode switch: a rule that holds a bit field is a bit rule [7, 8].  The notation differs from the sketch above in three small ways that
the implementation settled: a place is `name@K:N` (`@` is "at", as in Ada's
`at 0 range 3 .. 7`; the check that a field starts at bit K), a choice is
`name:( ?(guard) a | b )`, and an octet count is `name:[expr]` over the fields
read before it (`options:[ihl*4 - 20]`).  The parser is also a writer: the same
grammar turns a tree back into bytes, and refuses a value that does not fit or a
length that disagrees with what it describes.  The remaining gaps are those
named above: payloads bounded by an enclosing length, and checksums.

## 5. Implementation

### 5.1 The allocation storm

The first implementation lesson is about memory.  The unoptimized generated parser
materializes every token as a heap string (`lex_dup` in the lexer) and then,
for every string- or number-valued field, copies the token's text into the
result tree (`strdup`).  For a 100k-rule ruleset that is on the order of two
million `malloc`s and two million copies of short strings.  The first
generator, run on §6's toy ruleset, peaks at 122 MB, about 1.25 KB per rule,
nearly all of it these transient copies rather than the result tree itself.

The first fix is to stop allocating per token.  A token becomes a zero-copy
slice — `(kind, offset, length)` into the source buffer — so lexing allocates
nothing per token, and the result tree copies each field's text once, into an
arena allocated and freed once, instead of a `strdup` per field.  That cut the
toy ruleset to 53 MB.  The character model of §4.1 goes the rest of the way,
and removes the reason for the first fix: the token array is gone, so there is
no token to slice or allocate at all.  The parser reads the text in place, a
run-level scanner points into it, and a rule materializes only its result — a
string is a slice, copied to the arena only when it must outlive the text.  §6
measures this form: the toy ruleset peaks at 17 MB, about 177 bytes per rule,
text included.

### 5.2 UTF-8 in, UTF-8 out

The second lesson is about text.  A configuration file is bytes on disk but
characters to a human; an ASCII-only parser treats a multi-byte UTF-8 sequence
as three unrelated bytes, so `"café"` in a comment or literal is mangled on the
way through.  hbnf treats the schema and the config as UTF-8 end to end.  A
character rule decodes the code point under the cursor, so `%x20-10FFFF`
matches a multi-byte character as one; literals, words and quoted strings are
compared byte for byte, which is exact for UTF-8, since a code point has only
one encoding; and the emitted parser writes UTF-8 on the way out.  A literal
can name a non-ASCII character, and a comment can contain one.  (The
interpreter still works byte by byte.)

This is the same move as §4, seen from the encoding side: making the character
stream the unit of matching is what makes UTF-8 free.  A scanner may still
fast-path ASCII — compare one byte at a time and fall back to the code-point
path only on a non-ASCII byte — so the common case costs nothing.

### 5.3 Backends and the FFI story

hbnf is written in Ada.  `hbnf` is the front end: it parses a schema and
hands a typed rule tree to one of four emitters (`hbnf_c`, `hbnf_rust`,
`hbnf_zig`, `hbnf_ada`).  The emitters are structured identically: a type
analysis pass classifies each rule (scalar, enum, struct, list), then emits
declarations, `parse_<rule>` functions, and the lexer.  The emitted lexer is a
template parameterized by the schema's token definitions, not a fixed body.
The templates are Mustache; they are rendered by the project's own package, `HBNF_Template`, which reads
a template with a parser generated by hbnf itself, so the generator needs no
library beyond the Ada runtime.

The C backend is the reference and the one used for the FFI story: a shared
library `libhbnfconf` exposes `parse_config`, `conf_ptr`, and the error handler, and thin bindings wrap it for Python (ctypes), Ruby (Fiddle), Perl
(FFI::Platypus), and newLISP (`import`).  Dynamic languages use the C backend
rather than a native reimplementation, which keeps the fast path single and the
bindings trivial.

## 6. Evaluation

The motivating question is whether a generated parser can load a firewall
ruleset of the size OpenBSD operators actually deploy.  The evaluation
measures the generated C parser on two workloads: a toy pf-style schema, and
the full OpenBSD `pfctl` grammar.

**Setup.**  The toy schema has the shape of a pf rule — action (`pass`/
`block`/`match`), direction (`in`/`out`), interface, protocol, and a
`from`/`to` pair of address-plus-port — and its generator writes rules like
`pass in on em0 proto tcp from 192.168.3.7 port 51234 to 192.168.9.1 port
443`, 77 bytes each.  The pfctl rules are real pf syntax, `pass in quick on
em0 inet proto tcp from 10.1.2.3 port 1234 to 10.4.5.6 port 80 keep state`,
91 bytes each.  Both generators are deterministic and ship with the
schemas in the evaluation harness.  The parsers are
compiled with GCC at `-O2`.  Each parse runs in its own process, five
times; the time is the best of the five, wall-clock around the parse call,
and the memory is `getrusage`'s `ru_maxrss`.  Experiments ran on an AMD Ryzen 5 7600 (six cores, twelve threads).


**100,000 rules** (7.68 MB):

| tool | input | parse time | rules/s | MB/s | peak RSS |
|---|---:|---:|---:|---:|---:|
| hbnf (C backend) | 7.68 MB | 15 ms | 6.8 M rules/s | 526 MB/s | 17 MB |

**1,000,000 rules** (76.86 MB):

| tool | input | parse time | rules/s | MB/s | peak RSS |
|---|---:|---:|---:|---:|---:|
| hbnf (C backend) | 76.86 MB | 148 ms | 6.8 M rules/s | 520 MB/s | 137 MB |

_Measured 2026-11-05 on AMD Ryzen 5 7600 6-Core Processor (12 threads), load 3.27 on the host; gcc 14, byacc 20241231, bison 3.8.2, flex 2.6.4, peg/leg 0.1.18, tree-sitter 0.27.1, ANTLR 4.13.2 [12] on 21.0.12.1 2026-08-18; best of up to 5 runs (two at least, fewer for a parser that takes seconds, so that no parser costs more than about 30 s), one process per run, `gcc -O2`._


Throughput is linear in the rule count, at about 6.8 million rules and
526 MB per second, and memory is about 177 bytes per rule, text included.
This is the character-stream parser of §4.1: there is no token array — a
rule reads the text in place, a literal is a byte compare, and a keyword
alternation dispatches on the first byte.  Field strings are slices of the
source, moved to the arena (§5.1) only when they must outlive the text.

The toy is a minimal shape, so those numbers understate the real cost.  The
full grammar, with its 35-way filter-option alternation and its address,
port and interface parsing, does far more per rule:


| parser | rules | input | parse time | rules/s | MB/s | peak RSS |
|---|---:|---:|---:|---:|---:|---:|
| OpenBSD `pfctl` `parse.y`, `byacc` | 100,000 | 9.18 MB | 1.08 s | 93 K rules/s | 9 MB/s | 149.9 MB |
| hbnf `pfctl` grammar (compact default) | 100,000 | 9.18 MB | 113 ms | 886 K rules/s | 81 MB/s | 113.9 MB |
| hbnf `pfctl` grammar (`statements`) | 100,000 | 9.18 MB | 87 ms | 1,154 K rules/s | 106 MB/s | 116 MB |
| OpenBSD `pfctl` `parse.y`, `byacc` | 1,000,000 | 91.86 MB | 11.00 s | 91 K rules/s | 8 MB/s | 1,481.9 MB |
| hbnf `pfctl` grammar (compact default) | 1,000,000 | 91.86 MB | 1.10 s | 909 K rules/s | 84 MB/s | 1,123.3 MB |
| hbnf `pfctl` grammar (`statements`) | 1,000,000 | 91.86 MB | 1.06 s | 942 K rules/s | 87 MB/s | 1.1 GB |

_Measured 2026-11-05 on AMD Ryzen 5 7600 6-Core Processor (12 threads), load 3.27 on the host; gcc 14, byacc 20241231, bison 3.8.2, flex 2.6.4, peg/leg 0.1.18, tree-sitter 0.27.1, ANTLR 4.13.2 [12] on 21.0.12.1 2026-08-18; best of up to 5 runs (two at least, fewer for a parser that takes seconds, so that no parser costs more than about 30 s), one process per run, `gcc -O2`._


(`parse_file` is the `statements` driver: it reads the
file a block at a time and hands each statement to the action; the
toy's `parse_text` reads the whole file into memory first.)  Per rule the
full grammar is about 6 times slower than the toy and holds 7
times the memory: the tree is about 1.2 KB per rule.  The cost is the
grammar's own width — the 35-way filter-option alternation and the address,
port and interface parsing — and the layout: a list entry is sized for its
widest alternative whichever alternative matched.  (The C, Rust and Zig backends' compact
nodes, the default, hold a struct-valued field that only some alternatives use
by pointer; the Ada backend always holds a field that names a record behind an
access type, null until its alternative is taken, and keeps the alternatives'
strings, lists and numbers in the node.)

These are the figures for the plain parser, which keeps hbnf's own tree.  A
daemon binding does not: with `statements`, each statement's tree is handed
to the action and freed before the next statement is read (§3.2),
which is how the ntpd binding matches byacc's memory.  pfctl has no binding
yet.  So for the "load a big firewall ruleset" criterion, the honest number
today is that a 100,000-rule `pf.conf` parses in 0.1 s at
116 MB, and a 1,000,000-rule one in 1.1 s at 1.10 GB.

**Compactness.**  OpenBSD's `httpd.conf` is 2,490 lines of parse.y once comments are
left out: 63 rules and 79 keyword tokens, of which 248 lines are the rule notation, 1,057
the C actions and 1,185 the lexer, keyword table and helpers.  The HyperBNF grammar for the
same language is 185 lines; the shape survives (blocks, server options, TLS, fastcgi,
logging, MIME types).  What it does not contain is the actions: the typed tree and the
binder take their place for configuration, but only where the binding is written.

Across the nine daemons the saving depends on what is counted, and the table says
which.  A `parse.y` is a prologue, the grammar rules, the C code inside those rules
that builds the daemon's structures (the actions), and a hand-written lexer with its
keyword table after the second `%%`.  The rule notation alone is about the size of the
hbnf grammar (2,160 lines of yacc rules, 1,877 of hbnf including the shared lexical
file); hbnf's reader replaces the lexer and keyword table (about 47% of the lines in
a `parse.y`), and replaces the actions only where they are bound, which is so far
ntpd and unwind.  Where it is, the whole file shrinks by 52% and 60%.  For the other
seven the grammar parses and builds a typed tree, and the daemon's own struct-building
code is not yet attached.


| daemon | `parse.y` total | lexer, keywords, C | actions | rule notation | HyperBNF grammar |
|---|---:|---:|---:|---:|---:|
| bgpd | 5,540 | 2,530 | 2,494 | 516 | 501 |
| dhcpleased | 733 | 542 | 159 | 32 | 22 |
| httpd | 2,490 | 1,185 | 1,057 | 248 | 185 |
| ldpd | 1,498 | 868 | 484 | 146 | 114 |
| ntpd | 731 | 377 | 292 | 62 | 22 |
| pfctl | 5,885 | 2,524 | 2,777 | 584 | 492 |
| relayd | 3,426 | 1,266 | 1,814 | 346 | 323 |
| snmpd | 1,867 | 900 | 813 | 154 | 121 |
| unwind | 831 | 593 | 166 | 72 | 67 |
| shared `obconf.hbnf` | | | | | 30 |
| **nine daemons** | **23,001** | **10,785** | **10,056** | **2,160** | **1,877** |

Only the rule notation is directly comparable with the HyperBNF grammar; the
lexer is replaced by hbnf's reader, and the actions only where they are bound:

| daemon | `parse.y` total | HyperBNF grammar + bound actions | saved |
|---|---:|---:|---:|
| ntpd | 731 | 22 + 331 = 353 | **52%** |
| unwind | 831 | 67 + 264 = 331 | **60%** |


**Status.**  Implemented in the C backend: inline scanner actions (§4.3–4.4), the
`language` declaration, the preamble/epilogue blocks, zero-copy tokens and the string arena (§5.1),
keyword tables, statement-at-a-time parsing with macros and includes (§3.2),
`%emit` blocks that write a value as the parse proceeds instead of a tree, with
`rollback { }` for a retry past one, and layouts (`ast`, `tape`, `tailq`, `rb`) that
choose the data structure a grammar's parser builds.  The character-level grammar (§4.1) and the
UTF-8 code-point path (§5.2) are built in all four backends, as are left recursion read as a loop, `%i`,
repetition bounds, back-references and lookahead.  Rust, Zig and Ada do not have scanner
actions, keyword tables, statement-at-a-time parsing, `%emit` or the layouts other than `ast`.
Alternatives that begin alike are read once in all four backends.  The nine OpenBSD
daemon schemas compile through all four emitters.

## 7. Related work

**yacc/bison and lex/flex.**  The default answer, and the thing this work
departs from.  The split is principled (§2.2) but forces the token boundary to
be a lexer-level decision, which is exactly where the domain hacks accumulate.

Measured on the same toy language, a flex and byacc parser written the way a
`parse.y` is takes 3.5 times as long as hbnf's generated parser at 100,000
rules and 3.5 times at 1,000,000; against OpenBSD's own ntpd `parse.y`
through byacc, the ntpd binding parses a 100,000-sensor config in
79 ms against 55 ms (§6).

hbnf deliberately gives up three things yacc has, and each is a trade, not an
oversight.  (Left recursion, `list : list item | item`, is not among them: it is
read as a loop.)  *Semantic actions* — arbitrary C between rule symbols, run as the
parser reduces, with `$1`/`$2` access to sub-values — are the reason yacc is a
"compiler-compiler".  hbnf keeps a narrower form: an action is C attached
to a rule and run once per node in a bottom-up walk after the whole parse has
succeeded, so backtracking never re-runs a side effect and no action can steer
the parse.  A grammar without actions still yields a typed tree in all four
languages; a daemon binding adds actions only to build the daemon's own
structures, which is what a drop-in for its `parse.y` has to do.  An `%emit`
block is the other form: C that runs where its place in a rule is reached and builds the
author's own structure at once, and a grammar is refused where an emit sits under
something that can retry past it, unless `rollback { }` says how to put its effects back.  *Lexer start
conditions* (`%x STRING`) let one lexer re-tokenize the same bytes by parser
state; hbnf's scanner actions are stateless per token kind.  *Precedence declarations* (`%left`/`%right`) resolve expression
ambiguity declaratively; hbnf resolves it structurally with ordered choice.
None of these is beyond reach (§8), but a config schema needs none of them, and
their absence is what keeps the notation small.

**Parsing expression grammars.**  PEG (Ford [4]) removes the token split in the
other direction — ordered choice over characters — at the cost of ordered
choice's surprise (a later alternative is unreachable) and worst-case
backtracking.  hbnf compiles run-level scanners directly over the character stream with
first-byte dispatch and shared-prefix factoring, which is the property that
keeps the 100k-rule parse linear.

**Scannerless parsing.**  SDF and the Stratego/XT family [5, 11] parse without a
separate scanner, resolving ambiguity by disambiguation rules rather than by
choice order.  hbnf is likewise scannerless — there is no separate token-array
stage — using ordered choice and rule-local run scanners so the grammar
itself determines every word boundary.

**Tree-sitter and pest.**  Both [9, 10] are modern, incremental, error-tolerant parser
generators.  tree-sitter is built for source code that is edited and re-parsed
continually; HyperBNF is a meta-compiler that began with configuration files, where
a document is parsed once, and there self-contained single-file output, typed
trees and the `parse_config` shape matter more than incrementality.  On the
§6 toy language tree-sitter takes 14 times as long as hbnf for a cold parse, and
its incremental re-parse after a one-byte edit still takes 2.1 times
hbnf's cold parse.

**Scanner actions.**  A scanner action is a hand-written implementation of a formally
specified operation, kept in agreement with its spec.  Hand-optimizing a hot
path while a declarative spec stays the source of truth is an old idea in
systems — a native method for a bytecode, an intrinsic for a library routine —
and hbnf applies it one level down, to lexing: a token's BNF definition is the
spec, the hand-written scanner is the scanner action, and the agreement check is the
safety property that makes hand-optimizing a hot token acceptable.

## 8. Conclusion

This paper has described hbnf, a parser generator whose schema is an extension of
ABNF, whose generated parser reads a character stream directly with no separate
token-array lexer, and whose token definitions live in the grammar — as BNF, as
hand-written scanner actions cross-checked against a grammar twin, or as
refinements of either.  The generated parser loads 100,000 toy rules in 15 ms
(3.5× faster than `byacc+flex`) and 100,000 real `pf` rules in 113 ms compact
(9.5× faster than OpenBSD's native `parse.y` in less RAM), while compressing a
2,490-line yacc grammar to 185 lines.

Three broader directions remain for future work: richer reusable grammar
libraries with clean override semantics, full compiler-compiler pass support
across all four target languages (generated analyses, transformations, and
rewrite-based emitters), and emitting constrained-decoding grammars so language
models can consume the same schema directly — building on the token savings
observed here (35%–36% fewer tokens for JSON and 45%–46% for YAML 1.2 on
`o200k_base` and Qwen2.5) and recent serving-stack accuracy gains (92% to
100% [14]).

## References

[1] D. Crocker and P. Overell, "Augmented BNF for Syntax Specifications: ABNF,"
    RFC 5234, 2008.
[2] S. C. Johnson, "Yacc: Yet Another Compiler-Compiler," Bell Labs CSTR 32, 1975.
[3] M. E. Lesk and E. Schmidt, "Lex — A Lexical Analyzer Generator," Bell Labs CSTR 39, 1975.
[4] B. Ford, "Parsing Expression Grammars: A Recognition-Based Syntactic
    Foundation," POPL, 2004.
[5] E. Visser, "Scannerless Generalized-LR Parsing," Technical Report P9707,
    University of Amsterdam, 1997.
[6] OpenBSD Project, `usr.sbin/httpd/parse.y`, `sbin/pfctl/parse.y`, and related,
    <https://cvsweb.openbsd.org>.
[7] J. Bangert and N. Zeldovich, "Nail: A Practical Tool for Parsing and Generating
    Data Formats," OSDI, 2014.
[8] K. Fisher and R. Gruber, "PADS: A Domain-Specific Language for Processing Ad Hoc
    Data," PLDI, 2005.
[9] M. Brunsfeld et al., "Tree-sitter: An Incremental Parsing System for Programming
    Tools," <https://tree-sitter.github.io>.
[10] D. T. Dragomir et al., "pest: The Elegant Parser," <https://pest.rs>.
[11] M. Bravenboer, K. T. Kalleberg, R. Vermaas, and E. Visser, "Stratego/XT 0.17:
     A Language and Toolset for Program Transformation," *Science of Computer
     Programming*, 72(1–2), 2008.
[12] T. Parr, S. Harwell, and K. Fisher, "Adaptive LL(*) Parsing: The Power of Dynamic
     Analysis," OOPSLA, 2014.
[13] P. Kyzivat, "Case-Sensitive String Support in ABNF," RFC 7405, 2014.
[14] D. Donkervliet and J. Li, "Constrained Decoding for Reliable Tool Calling,"
     Ubicloud Engineering Report, 2026.
