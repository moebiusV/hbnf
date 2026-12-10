# ALGOL 68 Grammar Plan (`corpus/algol68/`)

> **Goal (`R598`, `R600`):** Complete ALGOL 68 front end within the **5,000-line soft limit**, demonstrating HyperBNF's W-grammar heritage (van Wijngaarden hyperrules, domains, facts, and GLR where needed).
> **Status:** Not yet started (`corpus/algol68/` has no grammars yet).
> **Engine Dependencies:** See [`../../ROADMAP.md`](../../ROADMAP.md) Phases 0, 1, 3 (GLR `R343`, scoped symbol/mode facts, indirect left recursion `R168`, stropping switches via Switch Phase 2).

---

## Implementation Order

1. [ ] **Reference Baseline:**
   - Collect the Revised Report on the Algorithmic Language ALGOL 68 (van Wijngaarden et al., 1975) syntax and an oracle compiler (`a68g` — Algol 68 Genie) plus test corpus.
2. [ ] **Stropping Regimes (Switch Phase 2 / Lexical Modes):**
   - Support standard stropping regimes cleanly via grammar modes: **UPPER** (modern `a68g` default), **POINT** (`.BEGIN`), and **QUOTE** (`'BEGIN'`) without duplicating the core grammar.
3. [ ] **Mode & Operator Declarations (Contexts + Facts):**
   - Track user-defined **mode indicants** (`MODE`), **operator priorities** (`PRIO 1..9`), and **user-defined operators** (`OP`) in scoped facts so mode indications vs. identifiers and dynamic operator precedence parse accurately.
   - Leverage HyperBNF parameterised hyperrules (`:=`) and domains (`::=`) for `NEST`/mode-family factoring where finite instantiation applies; keep unbounded mode equivalence/coercion checks in semantic epilogue code (`R619`).
4. [ ] **Core Language & Ambiguity:**
   - Clauses (serial, collateral, conditional, case, conformity, loop), coercions/casts, rowers/slices, formats (transput format denotations as a bounded island), pragmats & comments (`COMMENT`, `CO`, `#`, `¢`).
   - Use GLR only where genuine local ambiguity occurs (e.g., mode-cast vs. call/slice before mode lookup settles).
5. [ ] **Verification & Size Gate:**
   - Differential-test against `a68g --check` over standard ALGOL 68 test programs.
   - Report grammar + epilogue size against the 5,000-line soft limit and `bench/notation.sh` counts.
