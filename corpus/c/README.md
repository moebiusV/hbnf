# C in HyperBNF

One grammar for each dialect of C that has a yacc grammar to be measured against, each a layer on the
last and each checked with the compiler of its own time:

| grammar | dialect | checked against |
|---|---|---|
| `c79.hbnf`, `c79-words.hbnf` | the C of UNIX/32V (1979), as `usr/src/cmd/mip/cgram.y` and `scan.c` read it: no prototypes, `void` or `const`; `=+`; an initializer without its `=` | `tests/c79.sh` (22 small files) and `scripts/c79-scan.sh`: the 32V source tree itself, **901 files preprocessed with the 32V headers, all accepted** (26 more need headers its build generates) |
| `c89.hbnf`, `c89-words.hbnf` | ISO C90, strictly | `tests/c89.sh` (25 files) against `gcc -std=c89 -pedantic-errors` |
| `c99.hbnf`, `c99-words.hbnf` | ISO C99, strictly (no GNU forms) | `tests/c99.sh` (23 files) against `gcc -std=c99 -pedantic-errors`, and `GRAMMAR=c99 STD=c99 scripts/c-scan.sh`: **1,549 of the 1,580 units gcc accepts**; the 31 refused are GNU spellings and one string of bytes that are not UTF-8 |
| `pcc99.hbnf`, `pcc99-words.hbnf` | the C PCC's `cgram.y` (NetBSD trunk) reads: C99, the C11 forms it has (`_Alignas`, `_Atomic`, `_Generic`, `_Static_assert`, `_Noreturn`, `_Thread_local`), and its subset of the GNU extensions; a type may stand as a call's argument | `tests/pcc99.sh` (24 files, four kinds: good, bad, only PCC's grammar has, and GNU forms it lacks) and `GRAMMAR=pcc STD=gnu11 scripts/c-scan.sh`: 1,696 of the 1,953 units gcc 14 accepts; the 257 refused are what PCC's grammar has no production for (`__extension__` in glibc's headers, 132 of them; `__real__`, `__label__`, nested functions) and features newer than it |
| `gnu99.hbnf`, `gnu99-words.hbnf` | C99 and the GNU extensions GCC 4.0.4's bison grammar (`gcc/c-parse.in`) reads, which PCC's reads too; attributes and `asm` are in the grammar | `tests/gnu99.sh` (21 files) against `gcc -std=gnu99`, and `GRAMMAR=gnu99 STD=gnu99 scripts/c-scan.sh`: **1,883 of the 1,953 units gcc 14 accepts**; the 70 refused are features newer than GCC 4.0.4 (`_Float128`, `__int128`, `_Static_assert`, `[[ ]]` attributes) and one string of bytes that are not UTF-8 |
| `c11.hbnf`, `c-words.hbnf` | C11 and the GNU forms system headers use | below |

The notation comparison (`bench/notation.sh`) sets 32V's `cgram.y` against `c79`, PCC's against `pcc99` and
GCC 4.0.4's against `gnu99`.  C11, C17 and C23 are not in it: no yacc grammar of theirs exists to measure.

# C11 in HyperBNF

`c11.hbnf` is the grammar of ISO/IEC 9899:2011 Annex A with the standard's rule names, plus the GNU
forms system headers use; `c-words.hbnf` has the tokens as rules of characters.  It is the first piece
of a small C compiler written in HyperBNF (parse, check, lower, write), and it parses what a C preprocessor
produces.  The preprocessor is `cpp.hbnf` (below); the tools that scan other people's C can use gcc's (`gcc -E -P`) or this one.

## Pretty-printing

`pp.c` lays out a C99 program on the parser hbnf makes of `c99.hbnf` with `--writer`: the writer prints the
tree back token by token, and `pp.c` says what goes before each one, from the rule it stands in.  How to
build it is at the top of the file; `tests/c-pp.sh` checks it.  Comments and `#` lines are white space to
the grammar; `pp.c` keeps them where they stood, stepping over the source as the writer puts its tokens
out.  The program is read unpreprocessed: macro uses must be C as they stand.  The type names of the standard
headers are known (`size_t`, `FILE`, `uint32_t`, ...), and `-T name` makes another one known.

## Checked against gcc

- **`tests/c.sh`**: 57 small files, 38 that `gcc -fsyntax-only` accepts and 19 it refuses with a syntax
  error, all agreed on.  The grammar uses the typedef context (`context types`,
  `%bind`, `%scope`, `in` and `not in`); the script runs the C parser, and the Rust and Zig parsers where `rustc` and `zig` are installed (it does not run the Ada one).
- **`tests/layout.sh`** reads the same 57 files with `--layout=tape` (the parser writes a flat tape of
  words, not the tree) and agrees on every one.
- **`tests/sqlite.sh`**: the SQLite amalgamation, fetched by the pin in `bench/pins.txt`.  `c11`, `gnu99`,
  `pcc99` and `c99` accept it; `c89` refuses it (`long long`), as `gcc -std=c89 -pedantic-errors` does, and `c79`
  refuses it (prototypes, `void`, `const`).
- **`scripts/c-corpus.sh`** fetches the C corpora the pcc size work used (lua, zlib, lz4, cJSON, chibicc,
  c-testsuite, mbedtls, BearSSL, the SQLite amalgamation and gcc's c-torture execute tests), preprocesses
  every file with `gcc -E`, keeps the ones `gcc -fsyntax-only` accepts, and runs the generated parser.  On
  the day it was run: **2,481 translation units (90 MB), the grammar accepts 2,478**.  The three it refuses
  are a string literal with bytes that are not UTF-8, `register void *p asm ("rbx")` and a decimal-float
  constant (`0.DD`).  By corpus: bearssl 317, c-testsuite 220, lua 40, mbedtls 177, zlib 37, lz4 48, cJSON
  35, chibicc 18, sqlite 1, c-torture 1,588.  (The original pcc work used 900 files that pcc, clang and
  gcc all compiled; those lists are not in this repository, so this is the same projects, regenerated, and
  all the files gcc accepts.)
- **`scripts/c-scan.sh DIR...`**: the same over any directory of sources.  587 units of the prebsd checkouts
  and pcc's own sources (60 MB) and 426 of SIMH (43 MB) are also all accepted.  On 204 mutations of the SIMH
  units (a character, a line or a stray token removed or added), the grammar and gcc agree on every one whose
  gcc error is a syntax error (139 of 204; the rest are type errors, which a grammar does not check).

Speed is measured by `bench/cspeed.sh`: the generated parser (the typed tree) and `gcc -fsyntax-only` read
the same preprocessed files.

<!-- bench:cspeed -->

**47 translation units, 5.0 MB of preprocessed C** (Lua 5.4.7, zlib 1.3.1, the SQLite 3.45.1 amalgamation; best of 5 runs):

| tool | time | MB/s | peak memory, the largest unit alone (2.5 MB of C) |
|---|---:|---:|---:|
| hbnf (C backend), the C11 grammar, typed tree | 0.20 s | 24.4 MB/s | 47 MB |
| hbnf (C backend), the same grammar, `--layout=tape` | 0.12 s | 40.0 MB/s | 27 MB |
| `gcc -fsyntax-only` | 0.48 s | 10.4 MB/s | |

_2026-11-05; gcc (Debian 14.2.0-19) 14.2.0;ldd (Debian GLIBC 2.41-12+deb13u4) 2.41; `-O2`; hbnf 4d2f65a.  `gcc -fsyntax-only` also checks types and starts once for each file; the tree reads the whole program into memory, the tape a word or two for each token and rule._

<!-- /bench:cspeed -->

A ladder of binary operators looks once past its first operand (`tests/ladder.sh`, `--no-ladder`), and
alternatives that begin alike read that beginning once (`tests/factor.sh`, `tests/nest.sh`, `--no-factor`).

## How it is written

- **Typedefs.**  `typedef-name = known-type not in vars`, `known-type = identifier in types`: an identifier
  is a type if a typedef declarator has added it to the context `types`, and a variable if a declarator
  has since added it to `vars` (`int f(instr *instr)`).  A typedef declarator is `identifier %bind types
  += identifier`; a block, a function and a `for` are `%scope`s, so what they bind ends with them.
  `variable-name = identifier not in types | identifier in vars` keeps a typedef name from being a variable.
- **Ordered choice without reading twice.**  `assignment-expression = conditional-expression [
  assignment-operator assignment-expression ]` (the standard has `unary-expression assignment-operator
  assignment-expression | conditional-expression`, which reads the left side twice), and likewise for
  `external-declaration` and the specifiers.  The tree has an optional field where the standard has an
  alternative.
- **The expression levels are the standard's nested rules**, seventeen of them.  Nothing was wrong with
  that for correctness.  A table of levels was tried (`%left` lines in the manner of yacc) and set aside:
  it needed a construct of its own.
- **White space is one scanner** (`ws`), written once for each backend: blanks, comments, `#pragma` and
  `# line` (what the preprocessor leaves), and the GNU forms read as white space (`__attribute__((..))`,
  `__asm__("name")`, `__extension__`).

## Not done

Keywords outside the standard and GNU's common ones (`__label__`, `typeof` is done, `_Float128` and
friends are not), semantic checks (types, undeclared names, constraints such as "two
or more data types"), and a run of the C11 grammar through the Ada backend (`tests/c.sh` has none).

## GNU C99 and the preprocessor in one parse: `gnu99-cpp.hbnf`

`gnu99-cpp.hbnf` includes `gnu99.hbnf` and `cpp.hbnf` and runs the preprocessor's rules wherever the C grammar skips white space, so it reads a `.c` file as written: no preprocessing pass comes first.  The C rules see each macro's expansion and the parser keeps the record of what was replaced, which is what an error's line and column come from.  It uses GNU C99 unless the caller has chosen a standard.  C backend only; the caller sets `cpp_file` to the input's name before `parse_text`.

`pp-cpp.c` writes a program back laid out and unexpanded, reading it with the preprocessor:

```
hbnf corpus/c/gnu99-cpp.hbnf --backend=c --writer --ast > gnu99.c
cc -I runtime -include gnu99.c -o ppcpp corpus/c/pp-cpp.c
./ppcpp [-c] [-I dir] [-D name[=value]] [-U name] program.c > pretty.c
```

The tree of the expanded program gives the layout (`pp-layout.c`, shared with `pp.c`); the parser says where each token came from (`hbnf_source_span`), so what a header brought in is passed over and a macro's expansion is written as its use.  Branches not taken are kept just as they were.  Unlike `pp.c` it needs the headers, and knows their type names from them.  A conditional with `#elif` is kept whole and not laid out inside.

`sh tests/c-cpp.sh`: what the C rules read has the tokens `gcc -E` gives; errors are reported where they are; what is written back has the program's own tokens, comments and `#` lines, and prints the same again.  An error in the group an `#elif` chain keeps is reported at the chain's first line.

## The preprocessor: `cpp.hbnf`

The C preprocessor as a grammar: object and function macros with `#`, `##`, `__VA_ARGS__` and `__VA_OPT__`, conditionals with the `#if` expression, `#include` (and
`#include_next`, `#import`, `#embed`), `#line`, `#pragma once`, `_Pragma`, `#assert`, digraphs, trigraphs, the GNU predefined macros and the feature tests
(`__has_include`, `__has_attribute`, `__has_builtin`, ...), and gcc's diagnostics.  Its tables of what gcc defines and answers are made from gcc by
`tools/gen_gcc_tables.py` (`cpp-gnu.hbnf`, tied to the gcc named in its header: gcc 16.2.0).  The program is the parser and `tests/cpp-main.c`, which takes gcc's options
(`-undef -nostdinc -trigraphs -I -D -U`); `cpp_output` makes the text a compiler's `-E` gives.  C backend only: of the 1,409 lines of `cpp.hbnf`, about 1,190 are native C in its prologue and epilogue (the lines between `{` and `}` at the start and end of the file) and about 215 are grammar; the rewrites (`=>`, `=>>`) call that C, and Rust, Zig and Ada refuse `hidden`, `hiding` and a template function.

How it is checked, with gcc the authority and clang compared:
- `sh tests/cpp.sh` (`GCC=/path/to/gcc` for another gcc): every file of `tests/cpp` against gcc's tokens, clang's, and the C99 grammar's reading of the result;
  the diagnostics of `tests/cpp/diag`; random programs; and the harness's own checks.
- `python3 scripts/cpp-scan.py DIR...`: a differential over any directory of C files (gcc's own `gcc.dg/cpp` testsuite, say), in classes.
- `python3 scripts/cc-scan.py DIR...`: the same for a C grammar, preprocessed by gcc or (`--pp ours`) by this one, with `gcc -fsyntax-only` as the reference.
- `sh scripts/build-gcc.sh` builds gcc 16.2 (C only) to compare with; without it the gcc in the path is used (the checks that depend on its version say so).
