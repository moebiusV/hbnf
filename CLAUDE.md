# CLAUDE.md — HBNF Repository Instructions

## Single Source of Truth

- **`ROADMAP.md`** is the **one authoritative engineering document** for this repository. It holds the charter, invariants, target architecture (`R708`–`R724`), complete `[x]` implemented feature checklist, backend parity matrix, open bug register, dependency-ordered implementation roadmap, open author questions, and rejected decisions.
- **Do NOT create new planning, status, TODO, audit, or ledger `.md` files at the repository root.** The old fragmented notes (`RFCPLAN.md`, `CONTEXTS.md`, `TODO.md`, `LANGUAGES.md`, `ARCHITECTURE-AUDIT.md`, `CHARLAYER.md`, `COMPILER-COMPILER.md`, `IDREF.md`, `STYLE.md`, `decision-register.md`, `decisions-and-status.md`) have been consolidated into `ROADMAP.md` and removed. Always update `ROADMAP.md` in place.

## User & Reference Documentation (Keep Separate from `ROADMAP.md`)

- `README.md` — repository front door and benchmark tables (auto-updated by `bench/update-docs.sh`).
- `TUTORIAL.md` — user quickstart tutorial.
- `ABNF.md` — HyperBNF notation reference against RFC 5234.
- `WIRE.md` — wire/octet/bit-field layer manual.
- `WHY.md`, `HISTORY.md`, `METACOMPILERS.md`, `USENIXSUBMISSION.md` — design rationale, history, comparisons, and paper (`bench/update-docs.sh` updates benchmark blocks in `WHY.md`, `README.md`, `HISTORY.md`, `USENIXSUBMISSION.md`, and `corpus/c/README.md`).
- `obconf.md` — OpenBSD configuration format overview and daemon grammar index.

## Standing Engineering & Workflow Rules

1. **Correctness first, then speed** (`R573`). Never let the general case penalize the fast case; pay only for what a grammar uses.
2. **One language across all backends.** Every backend implements the same semantics. If a backend cannot represent a construct, reject it during schema validation with a source-located diagnostic — never silently alter its meaning.
3. **No unapproved syntax.** Show new grammar syntax and wait for author approval before implementing it.
4. **Ada functional style.** Follow the canonical guide at <https://moebiusv.github.io/ada-style-guidelines.html>.
5. **Grammar as single source of truth** (`R572`). Do not pivot parsers to ad-hoc Python/C scripts; fix HBNF or the grammar instead.
6. **Bug-fixing policy** (`R252`). Fix open bugs unless the fix would be pointless under the planned pipeline in `ROADMAP.md` §5.
7. **Branching policy** (`R203`). Abandon branches after merging to `main` and pushing; do not delete them.
8. **Hygiene.** Keep core dumps, tarballs, scratch notes, and build outputs out of git commits. Do not run quiet benchmarks until correctness work is settled (`R575`).
9. **Build & check.** Ada sources build via GNAT (`gnatmake -gnat2022` / `gprbuild` or the `ada-toolchain` container); run `tests/check.sh` after merging changes. Check `ROADMAP.md` §5 before porting C-only features into the retiring Ada emitters (`hbnf_{c,rust,zig,ada}.adb`).
