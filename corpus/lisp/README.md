# Lisp formatters and linter as rewrite grammars

A rewrite of [sift](https://github.com/jjba23/sift) (MIT, Guile) as hbnf grammars, C backend only: a formatter for
Scheme (Guile), Racket, Emacs Lisp and Common Lisp (the program `lispfmt`: `make`, then `lispfmt [OPTION]... [FILE]`), and three of its
lint rules.  `tests/lisp-fmt.sh` is the gate.

| File | What it is |
|---|---|
| `lisp-fmt.hbnf` | the formatter the four dialects share: a lossless, total reader and the rewrite rules, with the token scanners and the stack of open forms in C |
| `scheme-fmt.hbnf` `racket-fmt.hbnf` `elisp-fmt.hbnf` `cl-fmt.hbnf` | one dialect each: the data (`fmt_dialect`: the characters that end a symbol, whether `[` opens a list or a vector, the indent table, which forms take clauses) and `include "lisp-fmt.hbnf"` |
| `*-indent.inc` | sift's indent table of the dialect (Scheme 128 entries, Racket 99, Emacs Lisp 77, Common Lisp 85), from `src/sift/format.scm` |
| `scheme.hbnf` | the plain reader of Scheme, which the linter includes |
| `scheme-lint.hbnf` | lint rules as rewrites: sift's `simplify.scm` (eta-reduction, beta-reduction, let-simplification) as pattern, `%where` condition and replacement; includes `scheme.hbnf` and overrides `datum` |
| `scheme-scope.hbnf` | sift's unused-binding, unused-argument and duplicate-binding, and its practice rules (quote-of-constant, eq-on-literal, cond-else-not-last, duplicate-case-datum, case-literal-datum, apply-of-list, let-sibling, needless-let*, eq-nil, append-nothing, too-many-arguments): the grammar visits every list as its closer is read and hands it to a check in C; a rule with a fix records an edit, and `scope FILE --fix` writes the text with the edits made (the first of those that overlap; `SC_ONLY=RULE` keeps one rule's).  Scheme only so far.  The rules of the groups are in `lint-text.inc` (whitespace, comments, parens), `lint-bodies.inc` (bodies, naming), `lint-scheme.inc` (scheme.scm, ergonomics, composition), `lint-guix.inc` (Guix, sxml, gexp) and `lint-infer.inc` (call-arity, unused-definition, unused-import, literal-argument rules); `tests/practices` holds sift's Scheme cases of all of them (`tests/practices.rules` lists those gated, `tests/practices.sh` runs them); the options of a case (sift's configuration keys: `brackets`, `line-length`, `single-letter-names`, `field-macros`, `max-positional`, `inputs-simplification`, `max-cognitive-complexity` ...) are in `LINT_OPTIONS`, and `LINT_FILE` names the file so that the libraries of the files beside it are read (unused-import, library-not-found); `tests/practices-extra` has cases sift has none for (`run.sh BIN`) |
| `scheme-shadow.hbnf` | shadowing with hbnf's contexts: `let`, named `let`, `lambda` and `define` as productions that open a `%scope`, bind their names and say when one is already bound |
| `lispfmt.c` `lispfmt.h` | the program: reads the command line and the configuration, finds the dialect of the file, and calls the formatter of that dialect (the four are in one binary, each its own translation unit) |
| `grammar/` | the command line (`lispfmt-cli.hbnf`, on `grammars/optarg.hbnf`), the values of the options (`lispfmt-options.hbnf`) and the configuration file `sift.yaml` (`sift-yaml.hbnf`): the parsers generated from them are committed in `generated/`, with those of the four formatters, so building does not need hbnf (`make regen-parsers` makes them again; the gate checks they are what the grammars make) |
| `ranges.inc` | the character range a finding names (sift's `lint-warning-range`): the whole form for the rules with a fix, the run of blanks or the comment for the text rules; read from sift's own SARIF over its source and over Emacs, Racket and Common Lisp files |
| `compiler.c` `proc.c` `sources.c` | the compiler's second opinion (a process whose output the language server reads as it works; `grammar/compiler-out.hbnf` reads what guild, emacs and sbcl print), and the sources named by URL in `stdlib` (curl and tar, an unsafe archive refused) |
| `inflate.c` `inflate.h` | gzip read in memory (the `.el.gz` files of Emacs's library), no process made |
| `lispfmt.1` `lispfmt.yaml.5` | the manual of the program and of the configuration file (the second says what `sift-yaml.hbnf` says) |
| `Makefile` `regen-parsers.sh` | `make` builds `lispfmt`; `make regen-parsers` (not part of `all`); `make check` |
| `rewrite.c` `lint.c` | the driver: parse, then write the text the last rewrite left (`hbnf_x->rw.rr_buf`); a file with a NUL byte is refused |
| `build.sh` | `sh corpus/lisp/build.sh GRAMMAR OUT` |
| `unindent.c` `samecontent.c` | test tools: a file with its indentation taken off; whether two files differ by blanks and clause brackets only |
| `tests/` | sift's golden fixtures (`scheme racket elisp cl`), the 68 input/expected pairs of its formatter unit tests (`pairs/`, made by `extract-pairs.py`), the lint cases; `NOTICE` has sift's licence |

## How it works

The formatter keeps the author's line breaks and decides what stands between things, as sift does.  A `gap`
(blanks and newlines) is read by `gap-bad`, which has a `%where` that is true only when the gap is not what it should
be, and `=> fmt_gap(G)` replaces it; the parser goes on reading the new text, where `gap-ok` takes it.  What the gap
becomes depends on the form it is in, so C keeps a stack of open forms, each with the column its opener stands at in
the text written so far (the text before a rewrite is already final, so the column is read off the buffer), its head,
and where its first lines break: sift's `list-indent` as a function of that frame.  When the parse has ended the text
it holds is the formatted file.  The other rewrites are the same shape: two things with nothing between them get a
blank (`nogap`), a prefix loses the blanks before its datum (`pgap`), a conditional `#+f x` gets one blank between
feature and form, the clause lists of `cond` and `case` get square brackets in Scheme and Racket (the opener where the
clause begins, the closer when it is reached), and a `#;` datum comment moves with its line.

What differs between the dialects is data, so the grammar is one: the characters that end a symbol (`'` and `#`
among them in Emacs Lisp, not in Scheme), whether `[` and `{` open lists, whether a backslash quotes in a symbol,
`|symbol|`, `?a` characters, `#+` as a conditional (Common Lisp) or a Guix prefix, `#lang`, folding case in names
(Common Lisp), the indent table.  Macros the file defines (`defmacro`, and Emacs Lisp's `(declare (indent N))`) give
their calls an indent rule, read in one pass over the text before the parse.

The linter is the same mechanism: a rule that fires says what it found (code and the line in the text the user
wrote, `hbnf_orig_place`) and replaces the text, so a fix inside a fix is found too and the text left at the end is
the file with every fix made.

## Result

- sift's golden fixtures of the four dialects (3 + 1 + 4 + 11): byte for byte, and idempotent.
- the 68 input/expected pairs of sift's formatter unit tests that have no option beyond the dialect: all.
- all 15 of the 84 unit-test pairs that carry options, and each is a fixed point of its options; with `--sort
  --comment-align` the 7,000 files of the sweep keep every character and are idempotent.
- sift's own sources, formatted by sift: 175 files, 42,000 lines: all unchanged, and all restored exactly from a copy
  with the indentation taken off.  A 1,300-line file takes 5 ms.  The program with its command line and configuration file is 1494 hand-written lines (and 389 of indent tables), where sift's reader, formatter, node records, `config.scm`, `yaml.scm` and the option parsing of `cli.scm` are about 4,000 (the in-scope parts).
- 7,171 files that were not written for it (Racket's own collects, Emacs's lisp directory, Guile and other Schemes,
  Common Lisp libraries): none fails, none changes anything but blanks and the bracket of a clause, and formatting
  the output again changes nothing.  12 Emacs Lisp files (the Unicode tables) hold NUL bytes, which the generated
  parser cannot read, and are refused.
- lint: the three rules, with the diagnostics, on `tests/lint`.

## Scope rules (does hbnf's context machinery do the rest of the linter?)

A spike on Scheme, with sift's own cases as the oracle (`tests/scope`, `tests/shadow`; `extract-scope.py` made the first).

- **sift's three rules** (`scheme-scope.hbnf`): all 24 of its cases pass, sift's own 175 files have no unused binding (its CI
  gate), and 7,000 other files are read in 6 s.  The grammar contributes the walk: the list rules call a check as each
  closer is read, so every form is seen once with no tree.  The analysis is C (about 190 lines, against about 290 of
  Guile with the helpers they share), and it carries a second small reader, because a `%where` is given the text of what
  matched and no tags, `$K` is refused in a lookahead, and the contexts hold sets of names, not counts.  Two things the
  rules turned out to be: **they are not scope analysis**.  sift's unused-binding and unused-argument count how often a
  name is written anywhere under the form that binds it (fewer than two is unused: a shadowing inner binding, a quoted
  datum and a comment-out `#;` form all count as uses); its duplicate-binding compares the names of one binding list.
  There is nothing for a context to do in them.  `scheme.hbnf` is stricter than the formatter's scanners: it reads
  UTF-8 only, so a Latin-1 or EUC-JP file is refused.
- **a rule that is scope analysis** (`scheme-shadow.hbnf`, since removed from the linter: it named a checker that neither sift nor `list-checkers` has, so no one could select or exclude it): a binding whose name an enclosing form binds.  About 37 lines,
  almost all grammar: the binders are productions (`let` and kin, named `let`, `lambda`, function `define`), each opens a
  `%scope`, adds its names with `%bind bound += name` and says so when `name in bound`; C only prints the line.  The
  contexts give the lifetime for nothing (a scope ends with its form, and a form that is given up on takes its names
  back).  It finds 62 shadowings in sift's own source, two of which were read by hand and are real, and sift has no such
  rule.  Quoted data is read as code (a quoted `(let ((x 1)) ...)` binds), and every binding form of every dialect needs
  its production (about three lines each), so the rule grows with the language.
- **what the contexts cannot do**: say that a binding was never used *in its scope*.  That needs a state for each
  binding and the bindings of a scope when it ends; a context is a set of names, and `=> set += name` can record a use
  but not enumerate what was left.  The scope-aware unused-binding would be C with a stack of frames, as the formatter's
  is, and it would disagree with sift's where sift's count is wrong: `(let ((x 1)) (let ((x 2)) x))` has the outer `x`
  written three times and never read.
- **for the other 100 or so rules**: those that ask "is this name bound here" or "is this the same name as that" fit the
  contexts well; those that count, compare shapes of two forms, or look across the file (imports, definitions used
  elsewhere, complexity) are C over a reader, with the grammar as the walk.

## Options

The driver takes the options of sift's formatter as flags, `fmt --style=dangling --indent-char=tab --blank-lines=one
--brackets=parens FILE`; they set a struct of the core (`fmt_set_option`).  `style: dangling` puts the closer of a form
that spans lines on a line of its own at its opener's column (where nothing stood before the closer, the closer itself is
rewritten to newline, indent and itself; one deviation from sift: a closer after a line comment is never glued to it).
`indent-char: tab` writes the indentation as tabs and then blanks, `blank-lines: one` makes two top-level forms one blank
line apart, `brackets: parens|preserve` is the other way round for the clauses of cond and case, or none.  `--comment-align` pads the
comments that follow code on consecutive lines to one column (one blank past the longest line of code; the columns are read
as the parse goes, the blanks are put in by one pass over the finished text).  `--sort` (also `--alphabetical-sort`) puts
the top-level `define`, `define-public` and `define*` forms in alphabetical order, each with the comments that head it and
the comment that trails it, the blank lines and the forms that are not definitions staying where they were: a pass over
the text before it is read, using the same scanners as the parse.  `--indent-rule=NAME=SPEC` (repeatable) gives a macro of
the project its own indentation, which wins over the table: a column count, `body` (the indentation width in) or `align`
(under the first argument); `--indent=N` is that width (2).  Table entries are literal columns and do not scale with it, as
in sift.  Their oracle
is sift's `dangling` fixtures and the 11 unit-test pairs with options (`tests/pairs/*/NNN.opts`); with all of them on, a
sweep of the same 7,000 files is idempotent but for one (a Gauche file with `#[...]` character sets, which neither this
reader nor sift's knows).

## Codepages

A file in Latin-1, EUC-JP, Shift_JIS, GBK or Big5 is read and written byte for byte; only the blanks between things change.
The scanners work on bytes, and only the length of a character depends on the encoding (`fmt_chlen`): a byte that does not
begin a character is a character of its own, so no input is refused and a comment or a string is never cut short.  That
matters for Shift_JIS, GBK and Big5, whose trail bytes can be `\`, `[`, `|` (a byte-wise scan reads the second byte of a
character as a quote or a bracket); `--encoding=shift_jis` (also `latin1`, `euc-jp`, `gbk`, `big5`, and `utf-8`, the default)
tells the formatter where the characters are.  There is no conversion to UTF-8 and no table.  Before this, the comment and
string rules were character classes, which stop at a byte that is not UTF-8: a Latin-1 comment `; caf\xe9   (a  b)` lost the
blanks inside it, and the string `"caf\xe9   (a  b)"` lost its closing quote's place (`tests/encodings`).  `scheme.hbnf`
(the reader of the lint grammars) still reads UTF-8 only.  Syntax of other Schemes that derails the reader (Racket
here-strings `#<<`, Gauche `#[..]` and `#/../`) is shared with sift and shows in the sweep as a warning.

## Not done

the options in a configuration file (`indent-rules` among them; here they are flags) (`sift.yaml`, which per the repository's rules needs a grammar of its own);
the fourth simplify rule (composition) and the other 100 or so lint rules, most of
which walk scopes and definitions and are not patterns; the LSP.

A rewrite is spliced into the text in place, so the cost of a parse grows with the square of the text when there are
many rewrites: a 14 MB file of mangled code takes 18 s; a file of the size people write takes milliseconds.  The
tools read a text that ends at its first NUL (they call `parse_text`, not `parse_text_n`).

## Things the engine does that are not in the documents

- A `{ }` block before the file's last `include` is the preamble (top of the generated file), one after it is the
  epilogue (end of it); the blocks of an included file come before those of the file that includes it.  The runtime of
  the rewrites (`hbnf_rr_pending`, `hbnf_orig_place`, `hbnf_orig_offset`, `hbnf_x->rw.rr_buf`, `hbnf_x->rw.tpl_text`) is between
  them: declare it in the preamble, use it in the epilogue.  That is how one core serves four dialects: each dialect's
  preamble defines `fmt_dialect_get`, and the core's epilogue calls it.
- `%where` and `%bind` code is generated only if the grammar has a `context`.
- `%where` is part of the match: false fails the alternative.  A rewrite that is to be taken only when the text is not
  already right needs a second alternative that takes the text when it is.
- A text that a rewrite makes is read again by the rule that began where it was, so it must be a text that rule takes.
  A repetition whose loop test is outside the iteration (`*( !")" x )`) reads the iteration again at the closer, so the
  iteration must refuse it.
- A template function gets only the text of its tag; the text being read is `hbnf_x->rw.tpl_text`.
- A place in the text a rewrite made maps back to where that text began, so a rewrite of a large region makes every
  place in it wrong: rewrite the two brackets, not the list.
- `atom`, `str`, `word`, `int` are names of built-in types: a rule called `atom` is not the rule you wrote.
- In a lookahead, `$K` is refused.  A file that includes a `whitespace none` grammar must say it too.
