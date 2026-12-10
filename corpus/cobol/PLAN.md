# COBOL Grammar Plan (`corpus/cobol/`)

> **Goal (`R602`):** Full COBOL front end covering legacy and modern dialects (COBOL 85, 2002, 2014, 2023), within the 5,000-line soft limit per grammar (`R600`).
> **Engine Dependencies:** See [`../../ROADMAP.md`](../../ROADMAP.md) Phases 0–1 (keyword word-boundary `§26/34 & 51`, Zig nesting `§26/52`, Switch Phase 2, island own-`ws` & bounded islands, `charset` EBCDIC).

---

## Already Built (`main` `35603f4`)

- [x] **Free-format core (`cobol.hbnf`, 438 lines):** 4 divisions, nested programs, `FILE-CONTROL`, `SPECIAL-NAMES`, `REPOSITORY`, data levels `01`–`49`/`66`/`77`/`88`, `VALIDATE` & `VALIDATE-STATUS` (`R687`), `ACCEPT ... MESSAGE COUNT` (`R688`), XML/JSON verbs, 40+ verbs, `any of` data clauses, `"END-" + $K` terminators, `word - reserved-word` — **0 NIST free-format failures**, 2 GnuCOBOL scan gaps (`run_fundamental-076` conditional compilation, `syn_misc-065` ACUCOBOL GUI).
- [x] **Fixed-format overlay (`cobol-fixed.hbnf`, 49 lines):** Columns 1–6, 7, 72+ using `where (col ...)` across all 4 backends — **1 NIST fixed gap** (`NC205A`).
- [x] **First-slice `COPY`/`REPLACE` (`cobol-copy.hbnf`, 178 lines, C-only):** Statement-boundary `COPY ... REPLACING` and `REPLACE` as `=>` rewrites (17 tests in `tests/cobol-copy.sh`).

---

## Remaining Work (Ordered)

1. [ ] **Close fixed-format gaps:**
   - Fix `NC205A`: rejoin words and numeric literals split across column 72 and column 7 `-` continuation lines.
   - Expand tabs to 8-column stops (`30WS`) instead of counting a tab as 1 column.
   - Handle text in the indicator column cleanly.
2. [ ] **Token-stream preprocessor (`cobol-pp.hbnf`):**
   - Replace the statement-boundary-only `cobol-copy.hbnf` with a token-stream preprocessor operating between *any* two text-words (mid-statement, mid-clause, mid-expression).
   - Support nested `COPY`, `COPY ... SUPPRESS`, `REPLACE ALSO`, per-file fixed/free column stripping inside the include stack, and strict missing-copybook diagnostics with include-chain error spans.
   - Implement Compiler Directing Facility (`>>IF`, `>>ELSE`, `>>END-IF`, `>>EVALUATE`, `>>DEFINE`, `>>SET`, `>>TURN`) — closes GnuCOBOL `run_fundamental-076`.
3. [ ] **Dynamic modes via Switch Phase 2:**
   - Mid-file `>>SOURCE FORMAT FIXED|FREE` toggling (with return to host).
   - Dynamic `DECIMAL-POINT IS COMMA` toggling (replacing unconditional comma acceptance from `3e44aaa`).
   - Custom `CURRENCY SIGN` and per-dialect / per-division reserved-word sets.
4. [ ] **Islands:**
   - Isolated `PICTURE` micro-grammar with full validation (`9(5)`, floating edit symbols, `S`/`V`/`P`, `N`/`U`/`E` UTF-8/float pictures, custom currency).
   - Bounded islands for `EXEC SQL`, `EXEC CICS`, `EXEC DLI` (`... END-EXEC`), and JCL.
5. [ ] **Data-division facts & qualified names:**
   - Wire level hierarchy, `PICTURE` category, `OCCURS`, level-88 condition names, and `SPECIAL-NAMES` into facts.
   - Support qualified data-name resolution (`A OF B IN C`) to disambiguate abbreviated combined relation conditions (`IF A > B AND C`) and `OCCURS` subscripting vs. intrinsic function calls.
6. [ ] **COBOL 2002 / 2014 / 2023 dialects:**
   - OO COBOL: `CLASS-ID`, `INTERFACE-ID`, `FACTORY`, `OBJECT`, `METHOD-ID`, `PROPERTY`, `INVOKE`, `SELF`, `SUPER`, `TRY`/`CATCH`, parameterized classes.
   - 2014/2023 additions: `FUNCTION-ID`, `DYNAMIC LENGTH`, `FLOAT-BINARY`/`FLOAT-DECIMAL`, `U"..."`/`B"..."` literals, `B-AND`/`B-OR`/`B-XOR`/`B-SHIFT`, `LOCK`/`UNLOCK`.
7. [ ] **EBCDIC input & recovery:**
   - Support EBCDIC (`CP037`/`CP1140`) source files via `charset`.
   - Add opt-in error recovery at period (`.`), division, and verb boundaries.
   - Benchmark `any of` data-clause performance after migration (`R662`) and verify Zig on deep `IF`/`EVALUATE` once `§26/52` is fixed.
