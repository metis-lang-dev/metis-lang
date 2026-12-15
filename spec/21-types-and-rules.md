# 21 — types with subtypes and run-time members; a program carried as its rules

**Status: the language and metisc IMPLEMENTED 2026-12-15 (revisor, cross-concerns s-bc9a6dee; the user lifted the syntax
freeze of spec 00 for this). metispy parity: §9. Optimising the matcher is left for later, by the user's word: the
language first.**

## 1. Why

A variable ranged over the constants of one flat type, and a program was served as the table of its ground events. Two
things followed.

- **Size.** A rule over four types of 10, 10, 20 and 30 members is 60,000 events. The home's director was 251 rules and
  62,772 events; with a thousand classes of device it would be 828,504.
- **Slots.** What is known only at run time (a room, a device, a timer) had no name in a program, so a file declared
  `r1..r8` and its host kept the table from slots to rooms. Each household with a ninth room needed an edit.

The expansion is not in the logic: a rule with variables is the thing written, and its events are what it can do. So a
program is carried as its rules and these are matched against the state, and a type may take members when they come.

## 2. The type tree

    type device open.
    type light < device {porch} open.
    type dimmer < light open.

- `type t < p {…}.` puts `t` under `p`: every member of `t` is one of `p`. A type has at most one parent. The parent is
  declared in the unit or its base (`type-parent`), and no type is under itself.
- **A type's members** are its own constants, then those of each type under it, in declaration order. This is the
  grounding order (01-ir-spec §2).
- **A variable's type** is the narrowest among the positions it stands in; its place in the variable order is its first
  occurrence, as before. Two types of which neither is under the other are `var-type-conflict`, as before.
- `X : light` is a **type premise**, in a rule's, link's or Horn rule's body. It narrows `X`. It is no resource and
  binds nothing: like `<>`, it does not count for the range restriction.

A program that uses none of this compiles as it did, to the same events and the same key.

## 3. Open types

`type room open.`, `type room {hall} open.`: members arrive at run time.

- The host declares each member with one type (`member room study`). An atom over a name no one declared is refused, with
  the type it lacks. A member leaves once the state says no more of it than it brought (below).
- A constant of the program is never a member that arrives, and a rule cannot name one that does: `lit(study)` in a rule
  is the finding it always was (§5 of spec 00, constant membership).
- **What a member starts with** is the program's `#init` over its type: `#init free(T) 1` gives every member of `free`'s
  argument type one, the declared ones at the start and each other when it arrives. An atom named outright keeps its own
  count (`#init idle(boiler) 0`). One variable, at one place. What a member brought leaves with it.
  Over a closed type it is short for a line a constant.
- **A case says who is there**: `#member timer k1 k2` beside its `#init` lines. `--run`, `--wire` and the shell ground the
  program over them. They are the case's: the rule wire carries neither the members nor what is said of them.
- The arrived members are part of the state: of the snapshot (`member TYPE NAME` lines) and of the program key (§6).
- **A static row knows such a member by its type only.** `pushes(X, light, high) :- X : light.` holds of every light,
  now or later. A row may also say that two positions hold the same member: `above(X, X).` is true of each with itself,
  and of no two. What a row cannot say is that two differ; a rule can (`X <> Y`).
- **A thing of one program is a thing of another's class by a row.** A program reasons over its classes; another puts an
  open type under them and says of it what it is. All that is known of that class then holds of each member that comes,
  and no rule names the type:

      type individual < class open.               % once, beside the classes
      bwd is_a(individual, class).
      sub_class(X, K) :- is_a(X, K).

      type my_fan < individual open.              % the other program's: two lines
      is_a(X, airing) :- X : my_fan.
- Where a variable of a rule, a link or a static clause ranges over an open type, there is no table of events
  (`type-open`). To ground such a program, state the members, in its case or with `metisc --wire P --members room=hall,study`. A program
  that only declares an open type, or predicates over it, grounds as ever: the type changes none of its events.

A pack may put a type under one of its base's only when that one is open (`pack-extends-closed`): a closed type is one the
base has reasoned over as complete.

## 4. What a type must say: instances and interfaces

A static clause with a type premise is a type's **instance declaration**: it states once, for every member, what the type
is to the rules.

    bwd risks(act, risk).
    interface deeds (act) : risks.

    type booking < act open.
    risks(X, grave) :- X : booking.

`interface NAME (type) : p q.` requires a row of each static predicate named, for every type under `type` that takes
members and for every constant declared in one (`interface-incomplete`, at grounding and when the rules are emitted, so
with every pack admitted). The predicates are `bwd`, with an argument on the type's line of the tree
(`interface-member`); the first such argument is the one looked at.

**The interface's own type** may lack rows. Then it is a *base*: a member arrives only in a type under it, as an object is
never made of an abstract class alone. So may any type under it that has types under it: `type ha_device < individual
open.` with `ha_lamp` and `ha_dehumidifier` under it needs no `is_a` of its own when they have theirs.

**Rows add up and are never overridden.** A type has its parent's rows and its own. If `deed` is `light` and
`unlocking < deed` is `grave`, an unlocking is both, and a rule that asks for either finds it. What differs stands side by
side: `switching` and `unlocking`, each with its row. This is Horn logic, not a method table.

**`one p` asks for exactly one row.** `interface deeds (act) : one risks.` refuses the `unlocking` above
(`interface-many`): it has two. Use it where a rule reads the row as *the* answer, and two would let it take either. The
rows counted are the distinct ones the member stands in, the inherited ones included.

**Counted per kind.** A row whose other cells hold members yet to come stands for each kind of them. `does(on, begin,
X) :- X : ha_device.` is one row for a lamp and one for a dehumidifier. A row over `ha_device` and one over `ha_lamp`
are one row for a lamp. Each lamp's `is_a` says which class the verb then acts on (`corpus/types/devices.llp`). `one`
asks for one row for each kind. `does(on, set, X) :- X : ha_lamp.` beside it gives a lamp two, and is refused
(`refused/kind_twice.llp`). Rows over no member are counted as before, and stand beside each kind's.

**`may p` asks for nothing**: the rows of `p` are part of what is said under the interface, and a type may have none.
`one` and `may` before a name are marks; a predicate of either name can still be asked for, last in the list.

**`metisc --rows P` writes what a program says under its interfaces**, for a host that reads it: a plugin states what its
verbs are in another program's terms, and no rule of either need use those rows (the rule wire has only the tables a rule
uses). One record a line:

    W 1                                       the format (2: some row has a cell `=i`, §5)
    E interface type pred…                    each interface, its type, the predicates it asks for
    T type parent|- closed|open|base own…     the types under those, in declaration order
    H pred            h cell…                 the predicates' rows, sorted, as in the rule wire

A program whose rows are not complete is refused, as everywhere. It is no program: it has no key and nothing runs it.

## 5. The rule wire

`metisc --rules P [--extension E]…` writes the program as its rules. One record a line:

    M 1                                       the format (2: some row has a cell `=i`)
    N stages 0        G stage…                as many, their names
    B kind port                               the ports, as in a ground wire
    T type parent|- closed|open|base own…     the tree, in declaration order
    P pred type…                              a state predicate's signature
    H pred            h cell…                 a static predicate some rule uses; its rows, sorted
    R stage post weight name ; section…       a rule, or a link (post >= 0)
    F stage post weight name ; section…       a link marked `@first`
    A atom count      what a member of an open type brings: `free(T)`, its one variable for the member
    I atom count …    S steps

The sections of `R`, each left out when empty: `v` variable type pairs, in the variable order; `c` consumed, `o`
produced, `p` persistent, `g` static atoms; `d` the `<>` pairs; `w` port complement argument….

The rows are every answer of the static predicate, computed at the build. The cell `*t` stands for every run-time member
of `t` itself; a type under `t` has its own cell and its own rows, the inherited ones included. The cell `=i` is the
member that stands at the row's position `i` (from 1), so `h *t =1` is each member of `t` with itself, where `h *t *t` is
any two, one with itself among them. A row that another holds is left out. Only a file with such a cell is of format 2: a
reader of format 1 would take it for a constant, and refuses the file.

**A marked link.** In either wire a link marked `@first` is a record `F`, where others are `R` (here) or `E` (the ground
wire), and the file says `B needs first`. A runtime from before the mark stops at a record it does not know and would run
the rest without a word; a port kind it does not know it refuses. So it refuses the file. A program with no such link has
neither, and its wire and key are what they were.

**Order.** The events that may fire are found by joining the rules' atoms with the state, then with the rows. They come in
the normative order of 01-ir-spec: by canonical line within a stage's clauses, then its links. Events of one line stand by
their rule's place, then by their bindings, variable by variable in the order of its type. A member that arrived stands
after every declared one, and those bytewise among themselves: the order in which they arrived is not kept, so a snapshot
decides a run. `--members` places stated members alike, in whatever order they are given. So a rule program and the ground
program over the same members take the same steps from the same seed.

**In an image.** A package whose `domain.yaml` says `carried: rules` has `rules.wire` in its bundle where others have
`ground.wire`, and its sidecar a `rules` list (name, kind, stage, `%%` line, target; one entry a rule) with `events` empty.
Every package may choose for itself. A planner's sandbox stays with its events: a search walks them.

**What a host may ask.** Events have an index from when they are first met, and no place in a whole table. A host that read
the table asks the rules: their list (`metis_rt_rule_at`), what one can ever do under given values
(`metis_rt_instances`), the mask by rule name (`metis_rt_mask_rules`).

## 6. Keys and certification

The key of a rule wire is `program_key`'s form over another body: its lines from `N` on, without `I` and `S`; then a
`member TYPE NAME` line for each arrived member, sorted; then the stage and the counts. It covers the types, the rows and
the rules, and never equals a ground key. It is the key of the text's meaning as written: a rule renamed or moved changes
it, where a ground key looks only at the events.

A program with closed types can be ground once at the build, and everything that reads a ground program certifies it as
before. One with open types is certified **over stated members**: the claim names them. That it holds for any number is a
separate claim. No tool here proves it.

**What the host reads of a pred.** A member's sidecar lists each pred of its script under `atoms` as
`{"name", "doc", "args"}`, and `"marks": [{"name", "args"}]` when it has marks (spec 00 `mark`). `args` are its declared
argument types in order: a host reads an atom by them (`pursuing(aim, quality, level)`: the quality is its second
argument because the declaration says so), never by a regular expression of its own. The marks are the host's words
written into the rules: which preds it keeps, which end another, which it says as advice. The language checks only that
the names a mark gives are declared. Both live in the sidecar, so the image's hash covers them; neither is in the wire,
so no key of a program moves with them, and the sampler never reads them.

## 7. One concern, many agents

A concern that crosses agents (consent, ownership, outcome) is written once over an open type with an interface. An agent
is a pack that puts its types under it and states their rows. `corpus/types/concern`: `consent.llp` and `outcome.llp`
speak of `act`; `home.llp` brings `switching` and `unlocking`, `bookings.llp` brings `booking`; the desk is eight rules
with any number of agents.

Parametrised includes (`include "consent.llp" with (act = booking)`) were considered and left out. They make a copy of the
concern per agent, which is the expansion again, and two copies cannot see each other's acts: "one open question to the
owner at a time" could not be written.

One parent bounds this: a type can be under one concern's type only. Concerns that share a subject share its type, as
consent and outcome share `act`.

## 8. Moving a program

Nothing must move. A program with slots moves like this:

| before | after |
| --- | --- |
| `type room {r1..r8}.`, the host's slot table | `type room open.`, `member room study` |
| `classOf(d1, lamp)` read in each rule | `type lamp < device open.`, the member declared with its type |
| a rule for each class that inherits another's | the tree |
| a plugin's mapping file, its verbs to the director's | the plugin's types under the director's, and their rows |

## 9. metispy

metispy parses and compiles §2 to §4 with the same findings, and grounds over stated members. In its shell members arrive
with `member TYPE NAME…` and leave with `member TYPE ~NAME`; the program is then grounded anew over what is there. It does not emit or match
the rule wire: the differential check is `runtime/tools/rules_check`, rule wire against ground wire, in gate 31.

## 10. Open

- **The event table grows** with every event met. With members that come and go (a timer's id) it has no bound. An event
  index is kept until the next load; forgetting one needs a rule for who may still hold it.
- **Speed**: about twice the time of the ground tier on the director (0.026 against 0.013 ms), from 75 KB in place of
  12.3 MB.

## 11. The prune: a member nothing gives

**Status: metisc IMPLEMENTED 2026-12-15 (revisor, s-bc9a6dee ha-alignment slice 0). metispy: not yet; no program it
compiles is pruned (`--given` and `given:` are metisc's).**

A closed type may hold members that nothing outside ever gives. Her classes for every kind of device Home Assistant
knows are one such set: a home has a few of those devices, and every class her rules range over costs her director
its share of events (one class of function with no row of its own: 946 events of 72,498).

- **What is given.** `--given TYPE=a,b` (a case, `--wire`, `--rules`, `--rows`), or in a composition
  `given: {TYPE: [ports, PATH…]}`: of TYPE's members, only these come from outside. `ports` is each member's
  `port.rows`; a PATH is a rows file, or a directory whose `port.rows` files count; a member any of their cells names
  is given, with one exception. A row of `is_a` over a member yet to come (`*t C`: the class of a device kind t) gives
  C only when the same rows do something with t: a row of another relation names `*t`, or a member of one of t's
  subtypes. The class of a used kind is its own `is_a`, else its nearest parent's. So a port that includes a whole
  tree of device kinds (every leaf with its `is_a`) reaches only the classes of the kinds it acts on or reads, and
  the tree's other classes are not given (corpus/prune/tree). A type not listed is given whole, so a program or
  composition that says nothing compiles as it did.
- **What can fire.** Every predicate stays an input: the host may tell any atom. An atom over a member that is not
  given holds only if the start has it or an event that can fire makes it. An event that needs one that never holds
  can never fire.
- **What is dropped.** A member not given that no event that can fire names (in an atom, or in its substitution), and
  no rule or link names in its text, is dropped from its type, with every Horn row that names it, and the program is
  grounded again. Its events are then exactly those that could fire, and its wire, key, sidecar and rows are those of
  the program written without the member.
- **A member kept for its row.** Where an event that can fire is lost when grounded again, a row it needs held only
  through a member dropped (a parent in the tree, a chain, an order). That member is kept: one member for each such
  row, the first that brings it back. The compiler names it and the row (`warning prune-kept: … kept, for a row a kept
  event needs: chores (above(cleaning, procedure))`), and the rest are dropped again, to a fixpoint. A member kept so
  still never fires: its rows only are needed. Where no one member brings a row back, nothing is dropped.
- **What the host is told.** A member's sidecar lists what was dropped: `"pruned": [...]`. A host judges a thing only
  to a member that is left; a member dropped is unreached, never judged as the type above it.
- **Gate 33** (corpus/prune): not given, the wire of the program written without the member; given, the program's
  own; CONTROL, something was dropped; `chain.llp`, the member a kept row needs is kept by name and the other dropped.
  On her real director: nina-narratives `ontology/tools/prune_check.sh`.
- **What `given:` says is the host's word.** A member not given is one the host never tells. A composition that gives
  only what ports name, over her whole `class`, drops her hazards and arrivals too (44 classes of her live
  director), though her host tells those: give only the type whose members a port alone brings (`ported`).
