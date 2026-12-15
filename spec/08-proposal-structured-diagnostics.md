# PROPOSAL — structured diagnostics (findings as certified slices)

**Status: steps 1-3 IMPLEMENTED 2026-10-04 (user go-ahead); step 4
open.** Amendments agreed in review are recorded in §A at the end.

Origin: the REPL readability track (line:column diagnostics, metisc
d1fb730 / metispy 707c489) meets the loop's token problem: the
formalize repair loop today ships FINDINGS AS PROSE plus the whole
base source as vocabulary, so the model's context cost is
O(catalog) per round, and every other seat (console, narrator,
coworker) re-parses ad-hoc strings. The user's requirement, which
this proposal takes as the acceptance test:

> send the inexactness in the code to an LLM **without sending all
> the premises and source code**.

## D0 — the object

One diagnostic shape, identical in both toolchains and on every
surface (compiler findings, gate reports, runtime instruments, REPL
validation):

    Diagnostic:
      code      stable kebab ident (the registry, below)
      severity  error | warning | note
      loc       { file, line, col, decl }
                decl = the owning path: catalog/stage/rule,
                catalog/fact, catalog/weight ...
      subject   the offending construct pretty-printed ALONE —
                one rule, one fact, one decl, in canonical
                parse(pretty) form, with its %% doc
      context   the minimal closure that makes the subject readable
                WITHOUT the catalog: one line per declaration the
                subject references (pred signatures, the type's
                name+cardinality, the namespace row, the layer
                list). Mechanically derived from the subject's AST
                references; bounded (<= 12 lines, truncation is a
                diagnostic defect to fix, never silent)
      data      code-specific key->values (atom, namespace, the two
                conflicting types, budget numbers, duplicate name,
                scenario key ...) — everything a tool branches on
      hint      one imperative repair sentence (today's prose tail)

**The slice is the contract.** `subject + context + data + hint`
must be enough for a competent reader — human or model — to propose
the repair with no other material. That is checkable: the D5 gate
below runs the repair loop on diagnostics alone and it must converge
on the fixture suite as well as the full-source prompt does.

Renderings, both deterministic:

- wire/JSON: the object verbatim (loop reports gain `diagnostics:`
  beside the existing `findings:` strings, which become the text
  rendering and stay byte-identical across toolchains, as today);
- text (what the REPL and metisc stderr print):

      error containment-produce @ packmark.llp:9 (note/obs)
        %% pack observes heads: reads base state, writes only its own.
        obs [pack] : mkt * $heads -o seen * heads.
        | namespace st produce (dyn).
        | pred heads : st.
        | layers (dyn pack).
        -> packs may not produce base atoms: read it with $heads, or
           declare vocabulary in a namespace of your own

## D1 — the registry

Codes are API: stable, kebab-case, one per distinct inexactness.
Initial registry, from the strings both compilers emit today:

| code | severity | today's string (abbreviated) |
| --- | --- | --- |
| doc-missing | error | "missing %% doc (mandatory)" |
| containment-produce / -consume | error | "layer 'pack' may not produce 'heads'" |
| fact-not-bwd | error | "fact ...: predicate not declared bwd" |
| fact-var-conflict | error | "var X typed both nat and color" |
| var-untypable | error | "var N untypable" |
| fact-var-singleton | warning | (new, approved 2026-10-04) |
| const-not-in-type | error | (new, approved 2026-10-04) |
| ~~rule-name-collision~~ | warning | retired 2026-11-03: `rule-duplicate` holds every compile path (below) |
| provenance-shape | warning | "provenance is not `text ...`" |
| reads-undeclared | warning | ports reads outside declared scope |
| state-budget | note | "exact filter retained N states..." |
| horn-nonground | error | "non-ground Horn solution..." |
| exact-unreachable | note | trace's "exact=(out of exact reach)" |
| llm-endpoint | note | "[llm] endpoint unset / unusable (anthropic[:MODEL] \| command:ARGV)" |

Severity doctrine is unchanged: errors gate, warnings ride the
report, notes are instruments speaking. No silent promotion.

## D2 — parity as a golden

`corpus/diagnostics.llp`: one catalog violating every code once
(sectioned, commented). Both toolchains compile it and emit the
full diagnostic list; the JSON (minus file paths) and the text
rendering are committed goldens, and the parity gate diffs both.
A new code without a fixture row fails the gate — the registry
cannot drift from the implementations, in either direction.

## D3 — who emits what

- compilers (metisc compile.ml, metispy lang/compiler.py + typing):
  all structural findings/warnings;
- the gate cascade (formalize.admit_text_pack): wraps compiler
  diagnostics; classification and scenario budget overruns become
  diagnostics too (code `state-budget`, data carries step/support);
- runtime instruments (filter budgets, horn-nonground, exact
  unreachable): already structured exceptions — they gain their
  code and render through the same path;
- the REPL prints the text rendering; `version`/`llm` notes join.

One constructor per toolchain; no diagnostic is assembled ad-hoc
at the call site any more.

## D4 — REPL surface

`findings` (new verb) lists the serving catalog's current
diagnostics; `findings N` shows one in full (subject + context +
hint); the wire returns the JSON objects. Gate/revise reports print
diagnostics through the same renderer, so the console shows exactly
what the shell shows.

## D5 — the payoff gate (why this exists)

The formalize repair prompt becomes:

    system (prompts/formalize.txt)
    + the approved TEXT
    + the candidate's OWN source (it is being repaired)
    + the diagnostics — slices, not the base catalog

The base source leaves the prompt; vocabulary arrives only as the
context lines of the diagnostics that actually fired. Acceptance:
on the fixture suite (meadow + packmark + a diagnostics.llp-derived
repair set), the diagnostics-only prompt converges in <= the rounds
of today's full-source prompt, at a fraction of the tokens
(measured and recorded in the commit). If a repair fails for want
of context, the fix is a better slice for that code — never
"send the whole catalog again".

## Non-goals

- No change to WHAT is checked — this is plumbing for how findings
  travel, not new judgments (fact-var-singleton and
  const-not-in-type land through the normal review, this registry
  just names them).
- No severity changes to existing findings.
- No LSP protocol work beyond mapping loc 1:1 onto the existing
  line:col output (the dev server already speaks positions).

## Order of work

1. D0+D1 in both toolchains, migrating three codes end to end
   (doc-missing, containment-produce, fact-var-conflict) + D2
   golden.
2. Migrate the remaining compiler findings; gate report carries
   `diagnostics:`.
3. Runtime notes (budgets, horn-nonground) join; REPL `findings`
   verb + rendering.
4. D5: switch the repair loop, measure, record.

## A — amendments (step 1, agreed in review 2026-10-04)

A1. **Positions.** loc points at the DECLARED NAME's token: rule/link/
type/pred/bwd/namespace/port name; a fact's or Horn rule's head
predicate. Docs excluded. Non-semantic: metispy `compare=False`
fields (line, col, file); metisc `rloc` on rules plus `cdecl_locs`
aligned 1:1 with `cdecls` (beside the decl variants, so match sites
are untouched); `--roundtrip` compares through `Ast.strip_locs`.
`resolve_includes` splices locations with their decls, so an
included declaration keeps ITS file.

A2. **Context order (normative, byte parity):** the subject's preds
in source order (rule: body atoms then head, `one` dropped; link:
pre then post atoms; fact: its atom), first occurrence only, each as
its canonical `pred …`/`bwd …` line -> the namespaces of those preds
(pred decls only), first occurrence -> the types their signatures
name, first occurrence, as `type T: k constants` -> `layers (…)`
only for codes that concern layers (containment-*). Cap 12; overflow
raises a defect, never truncates. Own declarations win over a pack
base's. **Per-code narrowing** (the D0 remedy — "a better slice for
that code"): `var-type-unknown` kept only the `pred`/`bwd` lines
whose signature names the unknown type (road_zones `menter`'s
whole-rule closure overflowed the cap, 2026-10-07). Retired with the
code by spec 12 (§E): `type-unknown` is reported AT the signature, a
decl slice, so no narrowing is needed.

A3. **Subject** = the doc lines (`%% …`) + ONE canonical line from the
shared single-declaration printers (`rule_line`, `decl_line`), which
`pretty` itself now calls, so subject and pretty cannot drift.

A4. **`text`** is the LOCATION-FREE finding string (metispy's legacy
`line N:` prefix stays on its findings list, not in the diagnostic).

A5. **Text header:** `<severity> <code> @ <basename>:<line>:<col>
(<decl>)` (matching d1fb730's lex/parse format); `<input>` when the
source has no file. JSON carries the full path; goldens normalize it
to the basename. JSON = compact, fixed key order, non-ASCII raw
(python `json.dumps(ensure_ascii=False, separators=(",",":"))`,
mirrored by hand in metisc).

A6. **Kernel findings** (containment) are emitted where they fire:
the compiler precomputes each rule's/link's slice and threads it
through `Entry` (metispy `Entry.src`, `compare=False`; metisc
`e_src`), so admission copies it verbatim — no name lookup.

A7. **Surfaces.** metispy: `LangError` / `CatalogError` gain
`.diagnostics`, `CatalogDoc.diagnostics`, `compiler.diagnose(path)`;
metisc: `Compile.diagnostics ()` (exception payloads unchanged),
`metisc --diagnostics[-json] FILE`, `metisc --diag-registry`.

A8. **D2 is two fixtures**, because both compilers stop at
compiler-phase errors before the kernel typecheck (checking more
would change WHAT is reported — a non-goal): `corpus/diag/
diag_compile.llp` (compiler phase) and `diag_kernel.llp` (kernel
phase; its containment-produce subject lives in the included
`diag_dom.llp`, pinning include splicing). Gate 11 diffs text, JSON
and the registry; the registry's `migrated|pending` flag (every
migrated code must have a fixture row) is step-1 scaffolding,
removed when step 2 lands.

A9. **Codes migrated in step 1:** doc-missing (rules and links),
containment-produce, containment-consume (split: one code per
direction), fact-var-conflict (facts; rule var conflicts stay
strings until step 2).

## B — step 2 (2026-10-04)

B1. **The registry is code -> (severity, phase)**; the step-1
`migrated` flag is gone. phase says WHERE a code fires: compile |
kernel | admission (a D2 fixture row is REQUIRED — gate 11) | loop |
runtime (fixtures land with the REPL surface, step 3) | internal
(defensive kernel invariants unreachable from source: guard-not-bwd,
guard-var-undeclared, comment-missing, var-untyped, kind-unknown —
metispy unit tests on hand-built catalogs; their metisc parity is BY
CONSTRUCTION ONLY. Named item: metispy's kernel `untyped var` check
(var-untyped) has no metisc counterpart at all; harmless while
unreachable). The OCaml registry and hints are GENERATED from
metispy's (diag.ml says so); gate 11 and test_diagnostics diff both.

B2. **All compile, kernel and admission findings are diagnostics**
(registry rows), each emitted beside its legacy string at the same
point. fact-var-conflict / var-type-conflict are SIBLINGS (facts vs
rules/links), kept apart on purpose (codes are API). arity-mismatch
covers atom, reads and weight-call arity (the site is in data).

B3. **Decl slices beyond rules**: the kernel Catalog carries a
decl-source table (metispy `Catalog.srcs`, compare=False; metisc
`k_srcs`) keyed pred/x, bwd/x, namespace/y, type/t, filled by the
compiler, for catalog-level and admission findings. A decl-level
slice's context cites only what the decl references (a pred's
namespace, its arg types). pack-adds-stage's subject is the pack's
`stages (...)` line (decl `stages`, no source position);
extends-no-base's is `extends X.` (decl `catalog/<name>`).

B4. **D2 = five runs**, one per phase: diag_compile.llp,
diag_kernel.llp (+ included diag_dom.llp), diag_pack.llp against
diag_pack_base.llp (`metisc --diagnostics FILE --base BASE`;
metispy `diagnose(path, base=)` compiles AND admits), and the fatal
rows diag_cycle_a.llp/diag_cycle_b.llp (include-cycle) and
diag_extends.llp (extends-no-base). Every gated code fires EXACTLY
once (metispy asserts uniqueness).

B5. **Gate report**: the loop gate (formalize.admit_text_pack ->
`gate`/`revise`) carries `diagnostics:` (the JSON objects) beside
`findings:`.

B6. **Parity fixes found on the way** (both now byte-identical):
metisc named Horn entries `horn/<pred>`, metispy `horn/<head atom>` —
metisc now uses the head atom (clauses of one predicate stay
distinguishable); a namespace's layers were iterated in frozenset
order (metispy, nondeterministic) vs declaration order (metisc) —
both now SORTED. Open, not fixed: metispy's include resolution
accumulates `seen` across SIBLING includes, so a diamond (one file
included twice by siblings) is falsely a cycle in metispy, not in
metisc.

B7. `metisc --diagnostics*` LIST and exit 0 even when errors are
listed (stated in the usage text): a listing, not a compile.

## C — step 3 (2026-10-04)

C1. **Loop and runtime codes are emitted where they speak**, through
the same constructor; their slice is named by the INSTRUMENT
(`note(code, text, decl, subject, data)`: decl = query | map |
marginals | trace | scenario | llm | horn | factorize | provenance),
subject = the invocation. Loop: provenance-shape (subject = the
provenance line); rule-name-collision (the NEWCOMER entry's slice)
was retired 2026-11-03 (below). Runtime: state-budget (data:
step/steps/retained/budget/retry — the Σ-retained budget), exact-
unreachable (trace; reason: event cap | state budget | out of memory),
horn-nonground (`HornNonground(ValueError).diagnostic`),
reads-undeclared (`ScopeViolation(FactorizeError).diagnostic`; severity
corrected warning -> ERROR: it raises), llm-endpoint (no endpoint set, or
not usable: anthropic[:MODEL] | command:ARGV; Ollama dropped 2026-11-03). Exceptions keep their old types (callers' contract).
These surfaces are metispy-only (metisc has no loop, no exact
instruments); their fixtures are tests/lang/test_diagnostics_runtime.py,
one per code, with a coverage test tied to the registry.

C2. **REPL surface (D4).** `findings` lists the serving world's current
diagnostics — the served catalog's own (warnings), the last gate/revise
report's, then the session's runtime notes — one header line each;
`findings N` renders one in full. The wire op `findings [N]` returns
the JSON objects. `gate`/`revise` print their report, then its
diagnostics through the same text renderer (the wire keeps JSON). The
candidate's slices name their source `<candidate>`; the served file's
name its path (the REPL now parses with file=).

C3. **Header for unpositioned diagnostics**: `<severity> <code>
(<decl>)` — no `@ file:line:col` when line = 0 (runtime notes,
pack-adds-stage, extends-no-base). Both renderers; goldens regenerated.

C4. **Review fixes.** A pack's BASE that fails to compile is an error
in both toolchains (metisc exit 1, metispy raises), never listed as
the pack's diagnostics (gate 11 + a metispy test pin it). metispy's
include resolution extends `seen` along the recursion path only, like
metisc: a diamond include is no longer a false cycle (tested both
sides). The OCaml registry/hints generator is committed:
metispy/tools/gen_metisc_registry.py rewrites diag.ml's GENERATED block.

C5. **Open — needs a decision (a new judgment, not plumbing):**
duplicate declarations of one name are accepted silently, and the
toolchains DISAGREE on which wins: a duplicate weight port is
last-wins in metispy (dict) but first-wins in metisc (`List.assoc` over
the declaration list), so the two read different scopes. Proposal: a
compile finding `decl-duplicate` (pred/bwd/type/namespace/port) in
both toolchains, after a sweep of the committed catalogs.

## E — abstract types (spec 12, 2026-10-24)

E1. **Codes.** `type-unknown` (error, compile) at the first `pred`/
`bwd` signature naming an undeclared type, one per type; data
`{pred, type}`; its slice is the decl slice of that signature (B3).
`type-abstract` (WARNING, compile): the advisory of a type a unit
leaves abstract, at its `types (…)` line (decl `types/<t>`, subject
the `types` line, no context); data `{type}`. `type-incomplete`
(error, phase `ground`) at the same line, when the kernel grounds.
`var-type-unknown` is RETIRED (phase `retired`: kept so the code is
never reused, no emitter): every variable's type is a signature's.

E2. **Phases.** `ground` joins the gated phases (a D2 row is
required): a listing (`metisc --diagnostics*`, metispy `diagnose`)
runs the ground check after a clean compile — after admission, for a
pack — so it lists what grounding would refuse. `retired` codes need
no row.

E3. **D2 = six runs**: the five of B4 and diag_abstract.llp (ground:
a lifted file that compiles alone; `#steps 1`, so gate 11 also checks
that `metisc --run` refuses it, exit 1, with the committed words,
corpus/goldens/abstract_run_goldens.txt). diag_kernel.llp lost its
var-type-unknown row; diag_compile.llp gained the type-unknown row
(`bwd tint(shade).`, named twice, reported once).

## D — rhs-var-unbound (2026-10-23)

A rule whose right side names a variable no left-side atom binds was
accepted, and the grounder drew that variable over its whole type:
policy-tuning step 1's brain wrote `connect [dyn] : $in(Drawer, Desk) *
$here(Room) -o connected(Drawer_terminal_1, Desk_terminal_1).` and the
run was OOM-killed at its 6G cap (two free variables × 167 terms, per
`in` fact and room). The architect ruled it a compile error, after a
sweep of the committed catalogs (metis-catalog, metis-worlds, and the
toolchains' own corpora: 1904 rules, none relies on the draw).

`rhs-var-unbound` (error, compile), both toolchains at the same point
(after var-untypable), one diagnostic per free variable in head order;
data `{var}`; text `<rule>: variable <V> on the right side is bound
nowhere on the left`; hint "a rule produces only what it read or
consumed: bind <V> in an atom on the left; a fresh value needs a bwd
table or a constant". A `<>` guard binds nothing. D2 row: diag_compile
`u`. The loop's driver hears it through compiles() like any compile
error, before grounding.

## Amendment (2026-11-01, hiding-include s-bd3b639d; spec/18 §3): two compile errors at an include

- `hiding-unknown` (error, compile): `hiding` names no rule of the unit as spliced: a name it does not have, one a nested include already hid, a `qui` link's, or one alternative head's. Located at the include; the text lists the unit's rules.
- `hiding-shadow` (error, compile): a rule named like a hidden one stands in the includer, a sibling include or above a nested include: the override spec/18 §4 rejects. Located at the include that hides it.

There is no `hiding-unused`: a name hidden is by definition used.

## Amendment (2026-11-02, dup-rule-names s-dfb61f45; spec/18 §4): a rule named twice

- `rule-duplicate` (error, compile): a stage's merged blocks and includes hold one rule name twice. The location is the second rule.
- `pack-redeclares` gains `kind: rule`: a pack naming a rule of its base in the same stage.

A name twice in one block stays the parser's error. `rule-name-collision` (a warning: a short name across stages) is unchanged.

A stage link is a rule here (dup-rule-names step 2): a link's name twice among a program's links is `rule-duplicate`, a pack's over its base `pack-redeclares`, kind rule. The interface check and the link print a member's refusal as `<code>: <message>` when it has a diagnostic.

A rule and a link sharing a name are `rule-duplicate` too (dup-rule-names step 3), and over a pack's base `pack-redeclares`, kind rule.

A rule name in two stages is `rule-duplicate` too (dup-rule-names step 4): "rule aa is named twice in stages act and settle". `rule-name-collision` stays for what the loop checks before a compile (metispy `metis/lang/formalize.py`).

**Amendment 2026-11-03 (rule-name-collision retired).** metispy's `compile_catalog` runs the one-space-of-names check on what it is given, not only `resolve_includes` on a splice, so a catalog parsed and compiled without resolving its includes (`compile_catalog(parse(text))`, the generated catalogs, a gate's base) refuses a name twice as `load_llp` and metisc do. A pack over its base is `pack-redeclares` at admission. No compiled catalog, base or merged, can then hold a short name twice, and the loop's `rule-name-collision` warning had nothing left to see: it leaves the registry (both toolchains; `corpus/goldens/diag_registry.txt`).

## Amendment (2026-11-02, the closure declarations and the lint phase; spec/00 §5a, patterns CHECKS.md)

Five compile codes for `family` and `invariant`, D2 row diag_closure.llp: `family-member-unknown` (error), `family-produced` (error, located at the rule), `family-unread` (warning), `invariant-member-unknown` (error), `invariant-broken` (error, located at the rule; data `delta` as `+1`/`-1`). One compile code for `~p` (spec/00 §5b, 2026-12-16), D2 row diag_negation.llp: `negation-not-pair` (error, located at the rule; data `rule`, `pred`; its text names why there is no partner). Two for a family or an invariant over types (spec/00 §5a, 2026-12-16), D2 row diag_tuples.llp: `family-member-signature` and `invariant-member-signature` (error; data the member, `types`, `declared`); `invariant-broken` and `invariant-init` carry `tuple` when per tuple.

`invariant-init` (error, runtime): the init half, spoken by the REPL's `lint` and `python -m metis.lint`; data `invariant, members, total, held`.

A new phase `lint`, NOT gated (no D2 row; the codes have unit tests in each toolchain): shape findings over a program that compiles, severity warning, printed by `metisc --lint FILE` and `python -m metis.lint FILE [--manifest]` and the REPL verb `lint`, never by a plain compile:

- `state-dead-end`: a state pred the program's rules produce and none consumes (exempt: `__` protocol atoms, interface-package preds, family members, a manifest's out/resource/world-private and status atoms).
- `state-unproduced`: a pred some rule reads or consumes that no rule produces, no `#init` holds, and no manifest supplies (in, world-private).
- `rules-twin-body`: two rules of one stage with the same premises (variables renamed by first occurrence) and different heads.
- `report-ungated`: a rule consuming an atom whose last argument type is `tick__gen` without reading `$tick__gen` with the same variable.
- `stages-twice`: an includer and an included unit both state `stages` (or `layers`), differently.

`--strict` makes the lint exit 1 for CI. A lint is advice for a person and the pi loop's commenter (the catalog's Loop lines name the code); it never refuses a program.
