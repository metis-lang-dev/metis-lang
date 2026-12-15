# Rulescript v2 — language specification (rewrite exercise, phase 1)

Normative spec of the `.llp` surface, extracted from
`metis/lang/parser.py` + `ast.py` + `compiler.py`. Python remains the
reference implementation until the OCaml toolchain reaches golden
parity; where this document and Python disagree, Python wins and the
document gets fixed. Syntax was frozen at the concurrent-LL level
until 2026-12-15, when the user lifted the freeze for types (spec 21).

## 1. Lexical

Tokens, longest-match, in priority order:

    doc      %%<to end of line>          (kept; leading/trailing ws
                                          stripped after '%%')
    comment  %<not %><to end of line>    (dropped; also bare '%$')
    directive #<to end of line>          (dropped, like comment; a
                                          LINE whose first non-blank
                                          char is '#' is additionally
                                          an interpreter case line,
                                          §8 — never compiler input)
    string   "..."                       (no escapes, no newline)
    arrow    -o                          (must NOT be followed by
                                          [A-Za-z0-9_-])
    horn     :-
    ne       <>
    weight   @w
    range    ..
    num      \d+\.\d+ | \.\d+ | \d+
    ident    [A-Za-z][A-Za-z0-9_-]*      (hyphens legal inside)
    punct    one of  { } ( ) . , * : [ ] ~ $ <      (`<` after `<>`; spec 21)
    ws       [ \t\n]+                    (dropped)

Any other character is a lex error with its byte offset.

Case rule: an ident with uppercase first letter is a VARIABLE in term
position; lowercase-first (or num) is a constant.

Doc lines attach to the NEXT rule or link; they are part of the AST
(the unit a human approves) and are MANDATORY on every rule and link
(compile-time finding if missing). Multiple doc lines join with "\n".

## 2. Grammar (EBNF; `.` terminates every declaration)

    catalog     ::= [docs] "catalog" ident num "."  decl*
    decl        ::= include | extends | provenance | layers | stages
                  | typedecl | abstract | namespace | pred | bwd | port
                  | stagedef | link | hornfact | hornrule
                  | family | invariant | interface
    include     ::= "include" string ["hiding" "(" ident* ")"] "."
    extends     ::= "extends" ident "."
    provenance  ::= "provenance" ident string string "."
    layers      ::= "layers" "(" ident* ")" "."
    stages      ::= "stages" "(" ident* ")" "."      (only when
                     followed by "(" — else "stage"~ident collision)
    typedecl    ::= "type" ident ["<" ident]
                     ("{" typeconst* "}" ["open"] | "open") "."
                     (spec 21: the type it is under; `open`, members
                     arrive at run time)
    abstract    ::= "types" "(" ident* ")" "."       (only when
                     followed by "(" — elsewhere `types` is an
                     identifier; spec 12: ABSTRACT types, names whose
                     members a `type` decl in the spliced unit, or the
                     instance that includes this file, supplies)
    typeconst   ::= (ident|num) [".." (ident|num)]   (range sugar:
                     shared alpha prefix, inclusive int suffixes,
                     lo <= hi; EXPANDED IN THE AST — round-trip and
                     hashing see plain constants)
    namespace   ::= "namespace" ident "produce" "(" ident* ")"
                     ["consume" "(" ident* ")"] "."
    pred        ::= "pred" ident [sigargs] ":" ident mark* "."
    mark        ::= "@" ident [sigargs]       (a mark for the host: the
                     language gives it no meaning. It is carried, in
                     source order, to the pred's entry in the sidecar
                     (spec 21 §6) and printed in the unit's text, so a
                     mark changed changes the unit's key, never the
                     program's wire. Each name in its parentheses is a
                     declared pred, bwd, type or constant
                     (mark-name-unknown). `@w` and `@first` are a
                     rule's and a link's, refused on a pred)
    bwd         ::= "bwd" ident [sigargs] "."
    sigargs     ::= "(" ident ("," ident)* ")"
    family      ::= "family" ident [over] "(" ident+ ")" "."
    over        ::= "(" ident ("," ident)* ")"   (the types it is over, as a
                     pred's; §5a, 2026-12-16)
                     (only when followed by ident "(" — else
                     `family` is an identifier; the closure
                     declarations, §5a)
    invariant   ::= "invariant" ident [over] "(" ident+ ")" ":" num "."
                     (likewise; num is a whole number of tokens)
    interface   ::= "interface" ident "(" ident ")" ":" ident+ "."
                     (likewise an identifier elsewhere; spec 21 §4)
    port        ::= ("weight"|"guard"|"input"|"output") ident
                     [sigargs] [readsblock] "."
                     (readsblock legal on "weight" only)
    readsblock  ::= "reads" "{" [readpat ([","] readpat)*] "}"
    readpat     ::= atom ["if" atom ("*" atom)*]
    stagedef    ::= "stage" ident "{" rule* "}"
    rule        ::= [docs] ident "[" ident "]" ":" body "-o"
                     (althead | head ["@w" weightexpr]) "."
    althead     ::= "(" head "@w" weightexpr
                     ("|" head "@w" weightexpr)+ ")"
                     (the additive-plus sugar: EXPANDED IN THE PARSER
                     to one clause per branch, named <name>-1 ..
                     <name>-k, sharing the body — one CHOICE site;
                     weights mandatory per branch; <name>-<k> names
                     are reserved, duplicates rejected)
    body        ::= bodyelem ("*" bodyelem)*
    bodyelem    ::= distinct | typed | negation | atom
    negation    ::= "~" ident ("(" term ("," term)* ")")?   (§5b; not ~$p, not ~X : t)
    typed       ::= VARIDENT ":" ident       (a type premise, spec 21;
                     also in a link's and a Horn rule's body)
    distinct    ::= VARIDENT "<>" ident      (lookahead: ident with
                     uppercase first + next token <>)
    head        ::= "(" ")" | atom ("*" atom)*
                     ("()" is the LL unit, an alias of the atom
                     "one"; pretty() prints a sole-unit head as "()")
    atom        ::= ["$"] ident ["(" term ("," term)* ")"]
    term        ::= ident | num
    weightexpr  ::= num                       (static prior)
                  | ["~"] ident ["(" term ("," term)* ")"]  (port ref;
                     ~ = complement)
    link        ::= [docs] "qui" ident "[" ident "]" ":"
                     ident ["*" atom ("*" atom)*] "-o"
                     ident ["*" atom ("*" atom)*]
                     ["@w" num] ["@first"] "."
                     (`@w`: its odds against the links it is drawn
                     with, 1 when left out; a number, never a port.
                     `@first`: it goes before the stage's links that
                     have no such mark, 06-sampler-wire §4: an order,
                     no chance)
    hornfact    ::= atom "."
    hornrule    ::= atom ":-" (atom | typed) ("," (atom | typed))* "."

Any bare atom at top level is a Horn fact or (with `:-`) a Horn rule.

## 3. AST identity & round-trip

The AST is lossless: `parse(pretty(ast)) == ast` for every AST the
parser produces. `pretty` is the canonical printer (one decl per
line; stages indent rules by two spaces; docs re-emitted as `%% `
lines). Range sugar and comments are NOT represented (ranges expand,
comments drop).

## 4. Includes (RDDL-style lifting)

`include "path".` splices the included file's DECLS in place,
recursively; cycles are errors. A unit is spliced ONCE in a program: at
its first include, depth first, where nothing is hidden on the way to
it; a later include of it, also with nothing hidden on the way, adds
no declaration and no rule (`layers` and `stages` are adopted as
below). So a unit may include what it needs, whatever else the program
includes. The unit is the FILE: its real directory (links in the
directory's path followed) and its name, not the path's text, which
through a linked directory can name another file; a linked file, or a
copy, is another unit. Where a rule is hidden on one of the two ways
(at either include, or at one above it) the splice stays literal, and
a declaration or rule that comes twice is an error as it always was:
skipping the second would silently drop what the first one hid.
The path resolves to the first of
(the user's ruling, specialist-tree s-404d001f; both toolchains):
(1) the including file's directory; (2) the catalog root the session
runs in (the cwd-root rule: $METIS_CATALOG, else the cwd); (3)
$METIS_HOME, the one directory of the shared packages (iface/
protocol_domain.llp, iface/director_tree_domain.llp, …). A miss is
an error naming the three places searched. metispy defaults
METIS_HOME to its own metis/catalog; metisc has no default (a
certifier reads no interpreter). `metisc --keys` and `--interface`
print each include's place (dir | root | home), its path and the key
of what it resolved to, so a key never rests on an unprinted
environment.
`include "unit" hiding (name …).` (spec/18 §3) splices the unit minus
the rules named, by name and never by stage: the names are the rule
names of the unit as spliced, after its own includes. Resolution is
unchanged, and so is everything else of the unit (types, preds, ports,
stages, layers adoption). A hidden rule is simply absent: a stage all
of whose rules are hidden stays, empty, and it is legal; no event of
the rule exists; tokens other rules read or produce are untouched, and
the composition's interface check reports what that breaks, a hidden
rule being neither reader nor producer there. `hiding` is a set: a name
twice is silent, and the canonical form is sorted. A rule name takes
all its alternative heads; a head's own name (`r-1`) is no rule here,
nor is a `qui` link's, which would hide the stage it leads to: either
is the error `hiding-unknown`, like a name the unit does not have, or
one a nested include already hid. A rule named like a hidden one,
in the includer, in a sibling include or above a nested include, is
the error `hiding-shadow`: hiding and naming again is the override
spec/18 §4 rejects. A member's key covers the splice, so it covers
the set, and hiding a rule keys the same as a copy of the unit without
it. `--keys`, `--interface` and the image's lock (spec/17 §3.4,
`hiding: [names]` per include) carry the set beside the include's
place and key, and say nothing for an include that hides nothing.
A tool that reads a program as text and not through the parser (the
intents' splice in metispy and metis-agent) knows a hidden rule by a
line that starts `name [layer] :`, a known limit: a rule written on
its stage's opening line stays in that text.
A stage's blocks merge, in order, and a program has one space of names,
rules and links, across stages: a name twice, across blocks or includes
at any depth, is the error `rule-duplicate` (spec/18 §4). A unit
spliced once (above) brings its rules once, so a diamond is not that
error; where a hiding keeps the second splice literal, it is.
The includer keeps its own name/version/provenance. `layers` and
`stages` are ADOPTED from an included file iff the includer omits
them (domain file included by a generated instance file).
A domain file forward-declares the types its instance completes with
`types (t …).` (spec 12) — RDDL's `types { t : object; }` in the
domain, its `objects { t : {…}; }` in the instance being Metis's
`type t {…}.` — so that it compiles alone: it serves, it is listed,
and only grounding it is refused (§5).
`compile_catalog` on an AST that still contains includes is an error
— resolution is a separate pass.

## 5. Compilation to the kernel catalog (static semantics)

Order of processing is significant and specified.

1. Decl sweep 1 (in decl order): collect types (ordered! constant
   order is the grounding domain order), namespaces, pred→namespace,
   pred signatures, bwd signatures, ports. Weight ports with `reads`
   enter the reads table — PRESENCE of `reads` is the factorability
   contract; absent = opaque binding.
   ABSTRACT TYPES (spec 12): a name in `types (…)` that no `type`
   declaration of the unit (any decl order; the spliced unit) and no
   base type defines stays ABSTRACT: it enters the signature with no
   constants, after the defined types, and the catalog records it
   (metispy `Catalog.abstract`, metisc `k_abstract`, in `types`
   order). `types` repeated, or beside a `type` of the same name, is
   silent. Each one left abstract draws the advisory `type-abstract`
   (a WARNING, never a finding): "type 't' is abstract (types (…)):
   this unit grounds only through an instance that completes it".
   A `pred`/`bwd` signature naming a type that is neither defined nor
   abstract (own or base) is the finding `type-unknown` at that
   signature — one per type, at the first signature naming it:
   "<pred|bwd> <name>: 't' is not a type — declare it: `types (t).`
   when an instance completes it, or `type t {…}`." Port argument
   lists are not signatures in this sense (a weight port's are its
   formals) and are not checked.
2. Read-scope validation, per weight port with reads: formals must
   be uppercase vars; no `$` in scope atoms; arity match against
   declared sigs; scope atom's pred must be a declared resource pred
   (base's preds count under extends); every guard pred must be bwd;
   every scope-atom var must be bound by a formal or enumerated by a
   guard var.
3. Decl sweep 2 (in decl order):
   - Fact: pred must be bwd; becomes a Horn entry. Its vars (the
     SORTED set of var names in the atom) are UNIVERSALLY
     QUANTIFIED over the type each position declares — `plus(n0,N,N).`
     is Π N:nat, the Ceptre/Twelf reading of a bodiless clause — and
     typed like rule vars (one var at two differently-typed
     positions = finding). A query that leaves such a var unbound
     (Horn `solutions`, e.g. a reads-scope guard) is an error, not a
     silent non-ground answer: guard it with a predicate that
     enumerates it.
     A fact var occurring exactly ONCE draws an advisory WARNING
     (never a finding): `plus(n0,N,M).` almost always meant N twice.
     A deliberate don't-care is spelled `Any` or `Any<Name>` (the
     Ceptre corpus's own idiom, `solves_problem Any thirst water`) and
     stays silent. The warning text is byte-identical across
     toolchains (metis-lang gate 9).
   - CONSTANT MEMBERSHIP (facts, Horn rules, stage rules, links): a
     constant in an argument position must be a member of the type
     that position declares — `eq(red,n7)` with eq(nat,nat) is a
     finding per bad constant: "<where>: constant 'c' is not a <type>
     (<pred> argument <k>)". Positions whose type is abstract are
     skipped (no members yet: the instance that includes the file
     compiles the whole unit and checks them); a pack checks against
     base + own DEFINED types.
     metis-lang gate 10 pins the text.
   - HornRule: vars = SORTED set of var names in head+body.
   - Stage: per rule, in order:
     * doc mandatory;
     * VAR TYPE INFERENCE: walk `[body atoms (Atom only, guards
       included)] ++ head` in order, and within an atom the terms in
       order; a var's type is the declared arg type at every position
       it occupies; conflict or untypable var = finding. THE
       RESULTING INSERTION ORDER OF THE VAR TABLE IS SEMANTIC — it
       is the grounding enumeration order and the `[X=c,Y=d]` tag
       order (01-ir-spec §2).
     * RANGE RESTRICTION: every var of the head occurs in a body atom
       (Atom only; a `<>` binds nothing) — else finding
       `rhs-var-unbound` (error), once per var in head order. A rule
       produces only what it read or consumed; a fresh value needs a
       bwd table or a constant. (Accepted before 2026-10-23: the
       grounder drew such a var over its whole type.)
     * body classification: Distinct → distinct pairs; atom whose
       pred is bwd (own or inherited) → GUARD (Horn premise, never a
       resource); `$`-atom → persist; else consume.
     * head: produce, EXCEPT atoms named `one` (the LL unit — drops).
     * weight: absent → prior 1.0; `@w num` → prior num; `@w
       [~]f(args)` → prior 1.0 plus a WeightRef {factor, args (term
       names), complement} keyed by RULE name; findings if factor
       undeclared, an arg var is not a rule var, or (when f has
       reads) arg count ≠ declared formal count.
   - Link (`qui`): same inference over pre_atoms++post_atoms; same
     body classification on pre_atoms; bwd atom in POST is a
     finding; post_atoms are produce.
4. Horn entries carry layer = first declared layer (fallback
   "horn" when no layers).
5. If any findings: fail with ALL findings (accumulate, don't stop).
6. When not a pack (`extends` absent): run the kernel typecheck
   (§6); failure is a catalog error.
7. GROUNDING (the kernel's `ground`, both toolchains: `metisc --run`,
   `--wire`, a manifest case; the REPL's run) refuses a catalog with a
   type still abstract: the finding `type-incomplete` per such type,
   in `types` order, at its `types (…)` line — "type 't' has no
   members: declared by `types (…)`, completed by no `type t {…}` —
   the instance that includes this file supplies it". A pack may
   complete its base's abstract type (one definition in the pair;
   admission merges it in place of the abstract entry).

Packs (`extends`): base supplies sigs and bwd for inference;
layers/stages inherited when omitted; typecheck DEFERRED to
admission. (Out of the rewrite slice; contract only.)

## 5a. The closure declarations (2026-11-02, patterns CHECKS.md §4)

Two sets of propositions look alike and are not. A set the HOST
publishes exactly-one-of (a target family `below_target | at_target |
above_target`, a complementary pair) is an input: the rules cannot
prove it, only read it. A set the member's OWN rules hold
exactly-one-of (`idle | busy | away`) is the rules' state: provable
from the rule text, structurally, with no run.

`family NAME (p q r).` declares the first. Members are declared state
predicates (`pred`), the host's; the compiler checks:

- `family-member-unknown` (error): a member is not a declared state
  predicate.
- `family-produced` (error): a rule or link consumes or produces a
  member. A family is the host's; a rule reads a member with `$`.
- `family-unread` (warning): no rule reads any member.

The exclusivity itself (exactly one member holds at every tick) is a
property of the host, checked on a trace (metispy `python -m
metis.trace families`), never by the compiler.

`invariant NAME (p q r) : N.` declares the second: a linear
P-invariant over the member's own atoms. The compiler checks every
rule and link, in source order:

- `invariant-member-unknown` (error): as above.
- `invariant-broken` (error): the rule's token delta over the members
  (produced minus consumed, persistent reads count 0, all ground atoms
  of a member predicate count) is not 0. A pack's rules are checked
  against the base's invariants too.

A P-invariant holds in every reachable marking, so with
`invariant-broken` clean, "the sum over the members is N at every
reachable state" is a theorem of the net once the init holds N: the
init half is `invariant-init` (error, runtime phase), checked by the
REPL at `lint` and by `python -m metis.lint` against the file's
`#init` lines (directives are compiler-invisible, §8). This is the
interface check I5 (spec/15 §3, a resource's Δ(p) + Σ Δ(held) = 0)
generalized from resources to any declared sum.

**Over types (2026-12-16).** `family NAME(t, u) (p q).` and
`invariant NAME(t, u) (p q) : N.` hold per tuple: at each tuple of
(t, u) that holds a member, exactly one member (the family) or the sum
N (the invariant). A tuple that holds no member has no row: the host
publishes a family only where something is (a device of the kind, a
place with one), and an invariant's sum per tuple is kept, so a tuple
with none holds none ever. Every member is declared over exactly
(t, u), else `family-member-signature` / `invariant-member-signature`
(error). `invariant-broken` is per tuple: the members' atoms of a rule
grouped by their arguments as written, each group's delta 0 (data
`tuple`); `invariant-init` is per tuple held (data `tuple`); metispy
`trace families` checks exactly one member per tuple that holds one,
per tick. The form without types is unchanged: one member predicate
overall, members of any arities. That is why the types are stated, not
read off the members: a family whose members happened to share their
arguments would otherwise change meaning.

Both declarations are static assertions, not semantics: they are not
in the canonical key (spec/03), the pretty-printer prints them in
place, and a program with and without them has the same measure.
The order of emission (both toolchains): each family's unknown
members, each invariant's unknown members, then per rule and link in
source order `family-produced` then `invariant-broken`, then
`family-unread` per family.

## 5b. `~p`, the other member of a pair (2026-12-16)

A pair is a `family` of two members, or an `invariant` of two members
summing to 1 (§5a): in every reachable state exactly one of them holds.
So in a premise `~p` says "not p", and that is `$q`, the other member,
read. The compiler rewrites it so, after includes are resolved (and in
a pack, with its base's pairs too): the program, its canonical key
(spec/03), its IR, its ground and rule wires, its sidecar and its lint
are those of the same rules written `$q` by hand. The pretty-printer
keeps `~p` (parse (pretty a) = a); the source key of a unit, which is
over its text, is the only place the two spellings differ. No runtime
change; metispy mirrors it (`metis.lang.compiler.negate_pairs`).

A pair over types (§5a) holds one member per tuple, so `~p(X, a)` is
`$q(X, a)`, its arguments passed through, as many as the pair's types.
At a tuple holding no member neither holds, and `~p` does not fire
there: it reads "the other member holds", not "p is absent". A pair
over no types holds one member PREDICATE overall (metispy `trace
families` counts any atom of a member; an invariant counts every ground
atom), so there `~p` is exact only when neither member takes
arguments: `~p(a)` would not be `$q(a)` — `p(b)` may be the one that
holds.

`negation-not-pair` (error, at the rule): a `~p` that names no one
partner. Its words say which: a family or invariant with other than two
members, an invariant whose sum is not 1, a pair over no types whose
members take arguments, a pair over types read with another number of
arguments, p in two pairs with different partners, or p in no pair. The
parser refuses `~$p` (`~` already reads) and `~X : t` (a type premise is
no predicate). ci gate 34 (corpus/negation); D2 row diag_negation.llp.

## 6. Kernel typecheck (containment)

Per catalog: every pred's namespace declared; no pred both resource
and bwd; every namespace right references a declared layer. Per
entry: comment nonempty; layer declared; schema stage / link
endpoints declared; consume/produce
rights: entry's layer ∈ namespace's consume/produce set (READS are
always allowed — observation cannot violate containment); bwd preds
never resources; Horn world closed (head and body preds all bwd);
guards only on bwd preds; guard vars declared on the schema.

## 7. Numeric & misc invariants

- Weights parse by strtod (`float()`); printed back by `%g` in
  pretty and `%.17g` on the IR wire (bit-preserving round-trip).
- Catalog version is an int; provenance = (source, ref, date)
  strings, default ("hand", "catalog <name>", "unknown").
- Namespace `consume` omitted = same as produce.
- The `stages(...)` header is the PROGRAM stage order (semantic:
  initial stage is its first element unless overridden at ground
  time; the IR schedule follows it).

## 8. Interpreter directives (compiler-invisible)

A `.llp` may embed its own case as `#`-directive lines — the Ceptre
lineage's in-file `#trace`, restored as a comment class. This is NOT
new syntax under the freeze: the compiler lexes `#...` exactly like a
`%` comment, so the AST, the compiled catalog and the canonical
program_key are byte-identical with or without them.

A directive is a line whose first non-blank character is `#`; its
body is ONE case-manifest line, same vocabulary, same driver code
(`init <atom> <count>`, `member <type> <name> ...` and an `init` atom over a whole type
(21-types-and-rules §3), `steps <n>`, `seeds <n>`, `unknown <atom>`,
`query <atom>`, `lik <atom>=<v> ...`, `interactive <stage>`). At most
one `init` line per atom. `interactive <stage>` (the additive &,
Ceptre's `#interactive`) makes `--run` resolve that stage's CHOICE
externally: enabled events and their normalized weights are listed on
stderr, the selection is read from stdin, and EOF or unparseable
input falls back to the reference sampler draw (piped runs always
complete); the stdout wire (`T`/`F`/`Q`) is unchanged, and the
symbolic drivers ignore the directive. A trailing `#...` after code on the same line is lexed away
but is NOT a directive.

Two directives are the interpreter's, not the case's: `plugin <spec>`
(the port plugin that binds the catalog's weight ports and drives its
env, `pkg.mod:factory` or `file.py:factory` beside the catalog;
PLUGIN-PORTS.md) and `notch <file>` (a fitted overlay, the recorder's
`{"rows": [{port, args, row, notched}]}` file, shipped on that
plugin's registry at serve exactly as the REPL's `notch load <file>`
ships it; `notch pop` drops it, and a catalog served without the
directive prices with the plugin's base binding — the law-discovery
setting). Weight bindings are referee-side only, never symbolic, so
`metisc --run` and the symbolic drivers accept and ignore both, as a
manifest's `registry` line.

`metisc --run <file.llp>` builds the embedded case (`case` name =
the file's basename; `llp` = the file itself) and replays it on the
reference sampler: `I` init lines, then per seed a `T` line of fired
canonical event names (`-` if none) and the `F` final line
(06-sampler-wire), then `Q <atom> <hit>/<seeds>` presence counts.
Directives are a dev/discovery channel: certified expectations stay
in manifests, and pretty() does not reproduce directives (a
parse→pretty rewrite drops them).
