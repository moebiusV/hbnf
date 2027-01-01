# CLAUDE.md — HBNF Repository Instructions

## Single Sources of Truth (Strict Separation)

1. **`ROADMAP.md`** — **Engine & language roadmap** (charter, invariants, target 3-stage + builder pipeline `R708`–`R724`, open engine defects, dependency-ordered engine phases, open author questions, and rejected decisions).
2. **`IMPLEMENTED.md`** — **Grand unified implemented feature list** (`[x]` checklist of everything built and verified, 5-backend parity matrix, and shipped corpora). Move items here as they land.
3. **Grammar-specific plans (separate from the engine roadmap):**
   - `corpus/PLAN.md` — data, markup, scripting, RFC, and wire protocol grammars
   - `corpus/cobol/PLAN.md` — COBOL (85/2002/2014/2023)
   - `corpus/c/PLAN.md` — C (`c79`–`c23`) and `cpp.hbnf`
   - `corpus/cpp/PLAN.md` — C++ (through C++23)
   - `corpus/algol68/PLAN.md` — ALGOL 68
4. **Do NOT create new planning, status, TODO, audit, or register `.md` files at the repository root.** Always update `ROADMAP.md`, `IMPLEMENTED.md`, or the relevant `corpus/*/PLAN.md` in place.

## Documentation (Not Roadmap)

- `README.md` — repository front door and benchmark tables (`bench/update-docs.sh`).
- `TUTORIAL.md` — user quickstart tutorial.
- `REFERENCE.md` — HyperBNF language and dialect reference (descriptive documentation only, never a decision log).
- `WIRE.md` — wire/octet/bit-field layer manual.
- `WHY.md`, `HYPERHISTORY.md`, `METAHISTORY.md`, `METACOMPILERS.md`, `USENIXSUBMISSION-v2.md`, `USENIXSUBMISSION.md` (v1 snapshot) — design rationale, HyperBNF evolution history, parser-generator history (1943–2014), metacompiler comparisons, and USENIX systems paper (`bench/update-docs.sh` updates benchmark blocks in `WHY.md`, `README.md`, `METAHISTORY.md`, `USENIXSUBMISSION.md`, and `corpus/c/README.md`; `USENIXSUBMISSION-v2.md` needs quiet benchmark figures).
- `obconf.md` — OpenBSD configuration format overview and daemon grammar index.

## Standing Engineering & Workflow Rules

1. **Correctness first, then speed** (`R573`). Never let the general case penalize the fast case; pay only for what a grammar uses.
2. **One language across all backends.** Every backend implements the same semantics. If a backend cannot represent a construct, reject it during schema validation with a source-located diagnostic — never silently alter its meaning.
3. **No unapproved syntax.** Show new grammar syntax and wait for author approval before implementing it.
4. **Ada functional style.** Follow the canonical guide at <https://moebiusv.github.io/ada-style-guidelines.html>.
5. **Grammar as single source of truth** (`R572`). Do not pivot parsers to ad-hoc Python/C scripts; fix HBNF or the grammar instead.
6. **Bug-fixing policy** (`R252`). Fix open bugs unless the fix would be pointless under the planned pipeline in `ROADMAP.md` §4.
7. **Branching policy** (`R203`). Abandon branches after merging to `main` and pushing; do not delete them.
8. **Hygiene.** Keep core dumps, tarballs, scratch notes, and build outputs out of git commits. Do not run quiet benchmarks until correctness work is settled (`R575`).
9. **Build & check.** Ada sources build via GNAT (`gnatmake -gnat2022` / `gprbuild` or the `ada-toolchain` container); run `tests/check.sh` after merging changes. Check the Architectural Gate in `ROADMAP.md` §4 before porting C-only features into the retiring Ada emitters (`hbnf_{c,rust,zig,ada}.adb`).
10. **BNF-first minimalism.** Keep the simplicity of the original BNF. One spelling per concept. A new sigil must save three tokens or more at every use: show the counts and wait for approval. Multi-word English phrases stay bare (`any of`, `not in`, `all of`); `%keyword` stays where it echoes yacc and keeps off common rule names.
11. **No exponential blow-up in the official corpus.** If a corpus grammar is slow, the grammar is wrong or HBNF lacks an optimization. `HBNF_MAX_STEPS` is a net for fork bombs and hostile input only: never a repair, never a reason to drop a test.
12. **Memoize judiciously.** Factoring, automatic left-factoring and lookahead dispatch come first; selective, constant-space memoization only for rules flagged as repeated recursive prefixes or measured hot backtracking points.
