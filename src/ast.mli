(* SPDX-License-Identifier: Apache-2.0 *)
(* Lossless AST + canonical printer (contract: parse (pretty a) = a).
   Mirrors metis/lang/ast.py; ranges expand, comments drop, docs stay. *)

(* source position of a declaration — the DECLARED NAME's token
   (rule/link/type/pred/bwd name; a fact's or Horn rule's head
   predicate). Diagnostics only: never compiled, never keyed; the
   round-trip contract compares with locations stripped. *)
type loc = { file : string; line : int; col : int }

type term = TVar of string | TConst of string

type atom = { pred : string; terms : term list; persist : bool }

type body_elem = BAtom of atom | BDistinct of string * string
  | BNot of atom   (* `~p`: p one of a declared pair; read as `$q`, its partner (spec/00 §5b) *)

type weight =
  | WVal of float
  | WRef of { factor : string; wargs : term list; complement : bool }

type read_pattern = { ratom : atom; rguards : atom list }

type rule = {
  rname : string; rlayer : string; rdoc : string;
  rbody : body_elem list; rhead : atom list;
  rweight : weight option;
  rloc : loc }

type stage_d = { sname : string; srules : rule list }

type link_d = {
  lname : string; llayer : string; ldoc : string;
  lpre : string; lpre_atoms : atom list;
  lpost : string; lpost_atoms : atom list;
  lweight : float option;   (* `@w 3`: its odds against the links it is drawn with *)
  lfirst : bool }   (* `@first`: before the stage's other links *)

type port_kind = Weight | Guard | Input | Output

(* a type's place (spec 21): the type it is under, and whether members may
   arrive at run time (`type lamp < device {l1} open.`) *)
type kind = { parent : string option; opened : bool }

(* `X : lamp`, a premise on the variable's type, is an atom of this
   reserved static predicate: ":lamp"(X) *)
val is_type_atom : string -> bool

type decl =
  | DInclude of string * string list
  | DType of string * string list * kind
  | DTypes of string list      (* `types (a b).`: abstract type names (spec 12) *)
  | DNamespace of string * string list * string list option
  | DPred of string * string list * string * (string * string list) list   (* name, types, namespace, marks *)
  | DBwd of string * string list
  | DPort of { pkind : port_kind; pname : string;
               pargs : string list;
               preads : read_pattern list option }
  | DStage of stage_d
  | DLink of link_d
  | DFact of atom
  | DHorn of atom * atom list
  | DFamily of string * string list * string list
      (* ... and the types it is over: [] holds one member predicate overall; `family NAME(t, u) (p q).`
         one member per tuple of t x u, each member declared over exactly (t, u) (spec/00 §5a) *)
      (* `family NAME (p q r).`: a host-published exclusive family (spec/00 §5a) *)
  | DInvariant of string * string list * int * string list   (* ... and its types: the sum per tuple *)
      (* `invariant NAME (p q r) : N.`: a linear P-invariant over the members (spec/00 §5a) *)
  | DInterface of string * string * string list * (string * string) list
      (* `interface NAME (type) : p q.`: each type under `type` has rows of p and q (spec 21 §4) *)

type catalog = {
  cname : string; cversion : int;
  cprov : (string * string * string) option;
  clayers : string list; cstages : string list;
  cextends : string option;
  cdecls : decl list;
  cdecl_locs : loc list }   (* aligned 1:1 with cdecls *)

val no_loc : loc
val strip_locs : catalog -> catalog
(* zero every location: the round-trip equality and any structural
   AST comparison go through this *)

val term_str : term -> string
val atom_str : atom -> string
val rule_line : rule -> string
(* one clause, canonical, no doc/indent *)
val over_str : string list -> string
val decl_line : decl -> string
(* one top-level decl, canonical, no doc (not for stages) *)
val doc_lines : string -> string
val marks_text : (string * string list) list -> string
val pretty : catalog -> string

(* ` hiding (a b)`, or nothing for an empty set: the one form of the prints *)
val hiding_str : string list -> string

(* a rule's source name: alternative heads parse to <name>-<k> *)
val rule_base : string -> string
